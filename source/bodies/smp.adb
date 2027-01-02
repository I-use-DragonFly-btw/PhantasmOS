with System;
with System.Machine_Code;
with System.Storage_Elements;
with CPU_Topology;
with GIC;
with Heap;
with MMU;
with Per_CPU;
with SWKT;
with SWKT_Atomics;
with Timer;
with UART;

package body SMP is
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;
   use type System.Address;

   Secondary_Stack_Size : constant Unsigned_64 := 16#4000#; -- 16 KiB
   Kernel_VA_Base : constant Unsigned_64 := 16#FFFF_FFFC_0000_0000#;

   type Secondary_Boot_Args is record
   CPU_ID_Val : Unsigned_64; -- +0
   Stack_Top  : Unsigned_64; -- +8
   VBAR_EL1   : Unsigned_64; -- +16
   MAIR_EL1   : Unsigned_64; -- +24
   TCR_EL1    : Unsigned_64; -- +32
   TTBR0_EL1  : Unsigned_64; -- +40
   SCTLR_EL1  : Unsigned_64; -- +48
   TTBR1_EL1  : Unsigned_64; -- +56
end record
  with Convention => C,
       Alignment  => 64;

   type Secondary_Launch_Info is record
      Stack_Base : System.Address;
      Stack_Top  : Unsigned_64;
      Args_Raw   : System.Address;
   end record
     with Alignment => 8;

   Launch_Stride : constant := 24;

   pragma Compile_Time_Error
     (Secondary_Launch_Info'Size > Launch_Stride * 8,
      "Secondary_Launch_Info exceeds 24 bytes");

   Launch_Table : System.Address;
   Launch_Count : Natural;

   function Launch_Info_Addr (ID : Natural) return System.Address is
   begin
      return Launch_Table
        + Storage_Offset (Unsigned_64 (ID) * Unsigned_64 (Launch_Stride));
   end Launch_Info_Addr;

   function PSCI_CPU_ON_HVC
     (Target_MPIDR : Unsigned_64;
      Entry_PA     : System.Address;
      Ctx_PA       : System.Address) return Integer_64
     with Import,
          Convention    => C,
          External_Name => "psci_cpu_on_hvc";

   Secondary_Entry_Sym : Character
     with Import,
          Convention    => C,
          External_Name => "secondary_entry";

   function Read_VBAR_EL1 return Unsigned_64 is
      V : Unsigned_64;
   begin
      Asm ("mrs %0, vbar_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", V),
           Volatile => True);
      return V;
   end Read_VBAR_EL1;

   function Read_MAIR_EL1 return Unsigned_64 is
      V : Unsigned_64;
   begin
      Asm ("mrs %0, mair_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", V),
           Volatile => True);
      return V;
   end Read_MAIR_EL1;

   function Read_TCR_EL1 return Unsigned_64 is
      V : Unsigned_64;
   begin
      Asm ("mrs %0, tcr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", V),
           Volatile => True);
      return V;
   end Read_TCR_EL1;

   function Read_SCTLR_EL1 return Unsigned_64 is
      V : Unsigned_64;
   begin
      Asm ("mrs %0, sctlr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", V),
           Volatile => True);
      return V;
   end Read_SCTLR_EL1;

   procedure Start_Secondary_CPUs (CPU_Count : Positive) is
      VBAR        : constant Unsigned_64 := Read_VBAR_EL1;
      MAIR        : constant Unsigned_64 := Read_MAIR_EL1;
      TCR         : constant Unsigned_64 := Read_TCR_EL1;
      TTBR0       : constant Unsigned_64 := MMU.Boot_TTBR0_PA;
      TTBR1       : constant Unsigned_64 := MMU.Kernel_TTBR1_PA;
      SCTLR       : constant Unsigned_64 := Read_SCTLR_EL1;
      Table_Bytes : Unsigned_64;
   begin
      if CPU_Count <= 1 then
         return;
      end if;

      Table_Bytes :=
        (Unsigned_64 (CPU_Count) * Unsigned_64 (Launch_Stride)
         + Heap.Page_Size - 1)
        and not (Heap.Page_Size - 1);

      Launch_Count := 0;
      Launch_Table := Heap.Alloc (Heap.Low_Heap, Table_Bytes);
      if Launch_Table = System.Null_Address then
         UART.Put_String ("SMP: launch table alloc failed" & ASCII.LF);
         return;
      end if;

      for I in 0 .. CPU_Count - 1 loop
         declare
            Info : Secondary_Launch_Info
              with Import, Address => Launch_Info_Addr (I);
         begin
            Info :=
              (Stack_Base => System.Null_Address,
               Stack_Top  => 0,
               Args_Raw   => System.Null_Address);
         end;
      end loop;

      --  Pass 1: allocate and initialize every secondary core's boot stack
      --  and args block on Core 0 before releasing any core via PSCI.
      for ID in 1 .. CPU_Count - 1 loop
         declare
            Stack_Base : constant System.Address :=
              Heap.Alloc (Heap.High_Heap, Secondary_Stack_Size);
            Args_Raw   : constant System.Address :=
              Heap.Alloc (Heap.Low_Heap, 16#1000#);
            Info       : Secondary_Launch_Info
              with Import, Address => Launch_Info_Addr (ID);
         begin
            if Stack_Base = System.Null_Address
              or else Args_Raw = System.Null_Address
            then
               UART.Put_String ("SMP: alloc failed for CPU ");
               UART.Put_Hex (Unsigned_64 (ID));
               UART.Put_Char (ASCII.LF);
               return;
            end if;

            Info :=
              (Stack_Base => Stack_Base,
               Stack_Top  =>
                 Unsigned_64 (To_Integer (Stack_Base)) + Secondary_Stack_Size,
               Args_Raw   => Args_Raw);

            declare
               Args : Secondary_Boot_Args
                 with Import, Address => Args_Raw;
            begin
               Args :=
                 (CPU_ID_Val => Unsigned_64 (ID),
                  Stack_Top  => Info.Stack_Top,
                  VBAR_EL1   => VBAR,
                  MAIR_EL1   => MAIR,
                  TCR_EL1    => TCR,
                  TTBR0_EL1  => TTBR0,
                  SCTLR_EL1  => SCTLR,
                  TTBR1_EL1  => TTBR1);
            end;

            SWKT_Atomics.DSB_ISHST;
            Asm ("dc cvac, %0" & ASCII.LF & ASCII.HT & "dsb sy",
                 Inputs   => System.Address'Asm_Input ("r", Args_Raw),
                 Clobber  => "memory",
                 Volatile => True);
         end;
      end loop;

      Launch_Count := CPU_Count;
      SWKT_Atomics.DSB_ISHST;

      --  Pass 2: bring secondary cores online after all heap allocations finish.
      for ID in 1 .. CPU_Count - 1 loop
         declare
            Info    : Secondary_Launch_Info
              with Import, Address => Launch_Info_Addr (ID);
            MPIDR   : constant Unsigned_64 := CPU_Topology.Affinity_Of (ID);
            Args_PA : constant System.Address :=
              To_Address
                (Integer_Address
                   (Unsigned_64 (To_Integer (Info.Args_Raw)) - Kernel_VA_Base));
            Res     : Integer_64;
         begin
            Res := PSCI_CPU_ON_HVC
              (MPIDR, Secondary_Entry_Sym'Address, Args_PA);
            if Res /= 0 then
               UART.Put_String ("SMP: PSCI CPU_ON failed for CPU ");
               UART.Put_Hex (Unsigned_64 (ID));
               UART.Put_String (" res=");
               if Res < 0 then
                  UART.Put_Char ('-');
                  UART.Put_Hex (Unsigned_64 (-(Res + 1)) + 1);
               else
                  UART.Put_Hex (Unsigned_64 (Res));
               end if;
               UART.Put_String (" mpidr=");
               UART.Put_Hex (MPIDR);
               UART.Put_String (" entry=");
               UART.Put_Hex (Unsigned_64 (To_Integer (Secondary_Entry_Sym'Address)));
               UART.Put_String (" args=");
               UART.Put_Hex (Unsigned_64 (To_Integer (Args_PA)));
               UART.Put_Char (ASCII.LF);
            end if;
         end;
      end loop;
   end Start_Secondary_CPUs;

   procedure Secondary_Main (ID : Unsigned_64) is
      My_ID      : constant CPU_ID := CPU_ID (ID);
      Stack_Base : System.Address;
      Stack_Top  : System.Address;
   begin
      if Launch_Table = System.Null_Address
        or else ID = 0
        or else ID >= Unsigned_64 (Launch_Count)
      then
         loop
            Asm ("wfi", Volatile => True);
         end loop;
      end if;

      declare
         Info : Secondary_Launch_Info
           with Import, Address => Launch_Info_Addr (Natural (ID));
      begin
         Stack_Base := Info.Stack_Base;
         Stack_Top  := To_Address (Integer_Address (Info.Stack_Top));
      end;

      if Stack_Base = System.Null_Address then
         loop
            Asm ("wfi", Volatile => True);
         end loop;
      end if;

      if not SWKT.Init_CPU (My_ID, Stack_Base, Stack_Top) then
         loop
            Asm ("wfi", Volatile => True);
         end loop;
      end if;

      --  Per-core GIC CPU interface + local PPI timer & SGI doorbell
      GIC.Init;
      GIC.Enable_IRQ (Timer.Timer_INTID);
      GIC.Enable_IRQ (Integer (Per_CPU.IPI_SGI_ID));
      Timer.Init;

      Asm ("msr daifclr, #2", Volatile => True);

      loop
         SWKT.Idle_Once;
      end loop;
   end Secondary_Main;
end SMP;
