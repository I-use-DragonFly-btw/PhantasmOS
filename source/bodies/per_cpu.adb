with System.Machine_Code;
with System.Storage_Elements;
with SWKT_Atomics;
with CPU_Topology;
with Heap;

package body Per_CPU is
   use System.Machine_Code;
   use System.Storage_Elements;

   CPU_Stride : constant Unsigned_64 :=
     ((Unsigned_64 (Per_CPU_Data'Size) + 7) / 8 + 63) and not 63;

   Total_CPUs   : Positive    := 1;
   Pool_Base    : Unsigned_64 := 0;
   Online_Count : Unsigned_32 := 0;

   function Align4K (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + 16#FFF#) and not 16#FFF#;
   end Align4K;

   function Init_Pool (Count : Positive) return Boolean is
      Raw : System.Address;
   begin
      Total_CPUs := Count;
      Raw := Heap.Alloc (Heap.Low_Heap, Align4K (Unsigned_64 (Count) * CPU_Stride));
      if To_Integer (Raw) = 0 then
         Pool_Base := 0;
         return False;
      end if;

      Pool_Base := Unsigned_64 (To_Integer (Raw));
      for I in 0 .. Count - 1 loop
         declare
            C : Per_CPU_Data
              with Import, Address => Slot_Addr (I);
         begin
            C := (Self_ID => I, others => <>);
         end;
      end loop;
      return True;
   end Init_Pool;

   function Slot_Addr (ID : CPU_ID) return System.Address is
   begin
      return To_Address (Integer_Address (Pool_Base + Unsigned_64 (ID) * CPU_Stride));
   end Slot_Addr;

   procedure Bind_CPU (ID : CPU_ID; Idle : Task_Handle; F_Stack_Base : Unsigned_64) is
      Addr   : constant System.Address := Slot_Addr (ID);
      C      : Per_CPU_Data
        with Import, Address => Addr;
      Unused : Unsigned_32;
      pragma Unreferenced (Unused);
   begin
      C.Self_ID            := ID;
      C.Current            := Idle;
      C.Idle_Task          := Idle;
      C.Feather_Stack_Base := F_Stack_Base;
      C.Feather_Stack_Top  := (F_Stack_Base + Feather_Stack_Size) and not 16#F#;
      C.Online             := 1;

      Asm (Template =>
             "msr tpidr_el1, %0" & ASCII.LF &
             "isb",
           Inputs   => Unsigned_64'Asm_Input ("r", Unsigned_64 (To_Integer (Addr))),
           Clobber  => "memory",
           Volatile => True);

      Unused := SWKT_Atomics.Fetch_Add_U32 (Online_Count'Address, 1);
   end Bind_CPU;

   function Current_CPU_Addr return System.Address is
      Val : Unsigned_64;
   begin
      Asm (Template => "mrs %0, tpidr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", Val),
           Volatile => True);
      return To_Address (Integer_Address (Val));
   end Current_CPU_Addr;

   function My_CPU_ID return CPU_ID is
      use type System.Address;
      Addr : constant System.Address := Current_CPU_Addr;
   begin
      if Addr = System.Null_Address then
         return 0;
      end if;

      declare
         C : Per_CPU_Data
           with Import, Address => Addr;
      begin
         return C.Self_ID;
      end;
   end My_CPU_ID;

   function Online_CPU_Count return Unsigned_32 is
   begin
      return SWKT_Atomics.Load_Acquire_U32 (Online_Count'Address);
   end Online_CPU_Count;

   GICD_SGIR_Addr : constant Unsigned_64 := 16#FFFF_FFFC_0800_0F00#;

   procedure Send_IPI (Target : CPU_ID) is
      SGIR : Unsigned_32
        with Import, Volatile,
             Address => To_Address (Integer_Address (GICD_SGIR_Addr));
      Val  : Unsigned_32;
   begin
      if Online_CPU_Count <= 1 or else Target >= Total_CPUs then
         return;
      end if;

      --  GICv2 CPUTargetList covers CPUs 0 .. 7
      if Target < 8 then
         SWKT_Atomics.DSB_ISHST;
         --  TargetListFilter = 00 (use CPUTargetList), SGIINTID = IPI_SGI_ID (0)
         Val  := Shift_Left (Unsigned_32 (1), 16 + Target) or Unsigned_32 (IPI_SGI_ID);
         SGIR := Val;
      end if;
   end Send_IPI;
end Per_CPU;
