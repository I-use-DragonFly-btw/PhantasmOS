with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;
with Heap;
with MMU;
with SWKT_Types;
with SWKT;
with SWKT_Atomics;
with UART;
with PCB;
with VFS;

package body EL0_Entry is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;
   use type System.Address;

   Page_Size      : constant Unsigned_64 := 16#1000#;
   Kernel_VA_Base : constant Unsigned_64 := 16#FFFF_FFFC_0000_0000#;

   --  Keep aligned with Exec_Code_Base / Exec_Stack_Base / Exec_Stack_Top in pcb.adb
   --  (shell.S is position-independent; ensure no overlap with PCB.Default_Brk_Base).
   Load_Code_Base  : constant Unsigned_64 := 16#0040_0000#;
   Load_Stack_Base : constant Unsigned_64 := 16#007F_C000#;
   Load_Stack_Top  : constant Unsigned_64 := 16#0080_0000#;

   procedure Enter_EL0
     (Entry_PC : Unsigned_64;
      User_SP  : Unsigned_64;
      Arg      : Unsigned_64)
     with Import,
          Convention    => C,
          External_Name => "enter_el0";

   --  Shared launch parameters passed into the kernel-side trampoline task
   Launch_TTBR0      : Unsigned_64 := 0;
   Launch_Code_Addr  : Unsigned_64 := 0;
   Launch_Stack_Base : Unsigned_64 := 0;
   Launch_Stack_Top  : Unsigned_64 := 0;

   procedure Zero_Page (Addr : Unsigned_64) is
   begin
      --  Volatile word stores prevent GCC from lowering to memset under -nostdlib
      for Off in 0 .. (Page_Size / 8) - 1 loop
         declare
            Word : Unsigned_64
              with Import,
                   Volatile,
                   Address => To_Address (Integer_Address (Addr + Off * 8));
         begin
            Word := 0;
         end;
      end loop;
   end Zero_Page;

   procedure EL0_Task_Trampoline (Arg : Unsigned_64)
     with Convention => C;

   procedure EL0_Task_Trampoline (Arg : Unsigned_64) is
      TTBR0_PA    : constant Unsigned_64            := Launch_TTBR0;
      Cur_Task    : constant SWKT_Types.Task_Handle := SWKT.Current_Task;
      P_Addr      : constant System.Address         := PCB.Alloc_PCB;
      Unused_DAIF : Unsigned_64;
      pragma Unreferenced (Unused_DAIF);
   begin
      --  Keep IRQs masked through TTBR0 load and Enter_EL0's eret (SPSR_EL1 = 0)
      Unused_DAIF := SWKT_Atomics.Save_And_Mask_IRQ;

      if P_Addr = System.Null_Address then
         UART.Put_String ("EL0: Alloc_PCB failed" & ASCII.LF);
         return;
      end if;

      declare
         P : PCB.Process_Control_Block
           with Import, Address => P_Addr;
      begin
         P.TTBR0_PA    := TTBR0_PA;
         P.UStack_Base := Launch_Stack_Base;
         P.UStack_Top  := Launch_Stack_Top;
         P.User_Entry  := Launch_Code_Addr;
         P.Brk_Base    := PCB.Default_Brk_Base;
         P.Brk_Mapped  := PCB.Default_Brk_Base;
         P.User_Brk    := PCB.Default_Brk_Base;
         P.WDir_Id     := VFS.Root_Node;
         P.State       := PCB.Proc_Running;
         P.Task_Handle := Unsigned_64 (To_Integer (Cur_Task));
      end;
      PCB.Set_Current (Natural (SWKT.Current_CPU), P_Addr);

      if Cur_Task /= SWKT_Types.Null_Task then
         declare
            Cur_T : SWKT_Types.TCB
              with Import, Address => Cur_Task;
         begin
            Cur_T.User_TTBR0 := TTBR0_PA;
         end;
      end if;

      Asm
        ("msr ttbr0_el1, %0" & ASCII.LF &
         "isb"               & ASCII.LF &
         "tlbi vmalle1"      & ASCII.LF &
         "ic iallu"          & ASCII.LF &
         "dsb nsh"           & ASCII.LF &
         "isb",
         Inputs   => Unsigned_64'Asm_Input ("r", TTBR0_PA),
         Clobber  => "memory",
         Volatile => True);

      --  Drops to EL0t with PSTATE.DAIF = 0; does not return on success.
      Enter_EL0 (Launch_Code_Addr, Launch_Stack_Top, Arg);
   end EL0_Task_Trampoline;

   procedure Clean_Code_Page (Addr : Unsigned_64) is
   begin
      Asm
        ("dc cvau, %0" & ASCII.LF &
         "dsb ish"     & ASCII.LF &
         "ic ivau, %0" & ASCII.LF &
         "dsb ish"     & ASCII.LF &
         "isb",
         Inputs   => Unsigned_64'Asm_Input ("r", Addr),
         Clobber  => "memory",
         Volatile => True);
   end Clean_Code_Page;

   function Spawn_EL0_Stub (Arg : Unsigned_64 := 0) return SWKT_Types.Task_Handle is
      Code_Raw   : constant System.Address := Heap.Alloc (Heap.Low_Heap, Page_Size);
      Stack_Raw  : constant System.Address := Heap.Alloc (Heap.Low_Heap, Page_Size);
      Code_Addr  : Unsigned_64;
      Stack_Addr : Unsigned_64;
   begin
      if Code_Raw = System.Null_Address or else Stack_Raw = System.Null_Address then
         UART.Put_String ("EL0: alloc failed" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      Code_Addr  := Unsigned_64 (To_Integer (Code_Raw));
      Stack_Addr := Unsigned_64 (To_Integer (Stack_Raw));

      declare
         type Code_Words is array (0 .. 4) of Unsigned_32;
         Code : Code_Words
           with Import, Address => Code_Raw;
      begin
         Code (0) := 16#D280_0108#; -- mov x8, #8
         Code (1) := 16#D400_0001#; -- svc #0
         Code (2) := 16#D280_00C8#; -- mov x8, #6
         Code (3) := 16#D400_0001#; -- svc #0
         Code (4) := 16#1400_0000#; -- b .
      end;

      Clean_Code_Page (Code_Addr);

      if not MMU.Map_User_Code_4K (Code_Addr) then
         UART.Put_String ("EL0: Map_User_Code_4K failed" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      if not MMU.Map_User_Data_4K (Stack_Addr) then
         UART.Put_String ("EL0: Map_User_Data_4K failed" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      Launch_TTBR0      := MMU.User_TTBR0_PA;
      Launch_Code_Addr  := Code_Addr - Kernel_VA_Base;
      Launch_Stack_Base := Stack_Addr - Kernel_VA_Base;
      Launch_Stack_Top  := ((Stack_Addr - Kernel_VA_Base) + Page_Size) and not 16#F#;

      return SWKT.Spawn
        (Entry_Addr => EL0_Task_Trampoline'Address,
         Arg        => Arg,
         Tier       => SWKT_Types.Tier_Heavy);
   end Spawn_EL0_Stub;

   function Spawn_EL0_Path
     (Path      : String;
      Entry_Off : Unsigned_64 := 0;
      Arg       : Unsigned_64 := 0) return SWKT_Types.Task_Handle
   is
      use type VFS.Node_Kind;

      Max_Code   : constant Unsigned_64 :=
        Load_Stack_Base - Load_Code_Base - Page_Size;
      Root_Id    : constant Unsigned_64 := VFS.Root_Node;
      Attrs      : VFS.Attrs_Record;
      Node_Id    : Unsigned_64;
      Image_Len  : Unsigned_64;
      New_L1_PA  : Unsigned_64;
      File_Off   : Unsigned_64 := 0;
      Page_Off   : Unsigned_64 := 0;
      Total_Read : Unsigned_64 := 0;
      Stk_VA     : Unsigned_64 := Load_Stack_Base;
   begin
      if Root_Id = VFS.Invalid_Node
        or else Path'Length = 0
        or else Path'Length > VFS.Max_Path_Len
        or else (Entry_Off and 3) /= 0
      then
         UART.Put_String ("EL0: invalid exec args" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      if VFS.Get_Attrs
           (Root_Id,
            Path (Path'First)'Address,
            Unsigned_64 (Path'Length),
            Attrs) /= 0
      then
         UART.Put_String ("EL0: missing executable" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      if Attrs.Kind /= VFS.Node_File
        or else (Attrs.Mode and Shift_Left (VFS.Perm_X, VFS.Shift_Owner)) = 0
      then
         UART.Put_String ("EL0: not executable" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      Node_Id := VFS.Open
        (Root_Id,
         Path (Path'First)'Address,
         Unsigned_64 (Path'Length),
         VFS.Open_Read);
      if Node_Id = VFS.Invalid_Node then
         UART.Put_String ("EL0: open failed" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      Image_Len := VFS.File_Size (Node_Id);
      if Image_Len = 0
        or else Entry_Off >= Image_Len
        or else Image_Len > Max_Code
      then
         UART.Put_String ("EL0: bad image size" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      New_L1_PA := MMU.Create_User_L1;
      if New_L1_PA = 0 then
         UART.Put_String ("EL0: Create_User_L1 failed" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      while Page_Off < Image_Len loop
         declare
            Page_Addr : constant System.Address :=
              Heap.Alloc (Heap.High_Heap, Page_Size);
            Page_VA   : Unsigned_64;
            Page_PA   : Unsigned_64;
            Filled    : Unsigned_64 := 0;
            Got       : Integer_64;
         begin
            if Page_Addr = System.Null_Address then
               MMU.Free_User_Space (New_L1_PA, True);
               UART.Put_String ("EL0: code alloc failed" & ASCII.LF);
               return SWKT_Types.Null_Task;
            end if;

            Page_VA := Unsigned_64 (To_Integer (Page_Addr));
            Zero_Page (Page_VA);

            while Filled < Page_Size and then File_Off < Image_Len loop
               Got := VFS.Read (Node_Id, File_Off, Page_VA + Filled, Page_Size - Filled);
               if Got < 0 then
                  Heap.Free (Page_Addr);
                  MMU.Free_User_Space (New_L1_PA, True);
                  UART.Put_String ("EL0: code read failed" & ASCII.LF);
                  return SWKT_Types.Null_Task;
               end if;
               exit when Got = 0;
               Filled := Filled + Unsigned_64 (Got);
            end loop;

            if Filled = 0 then
               Heap.Free (Page_Addr);
               exit;
            end if;

            MMU.Sync_Code_Page_4K (Page_VA);

            Page_PA := Page_VA - Kernel_VA_Base;
            if not MMU.Map_User_Code_VA_4K
                     (New_L1_PA, Load_Code_Base + Page_Off, Page_PA)
            then
               Heap.Free (Page_Addr);
               MMU.Free_User_Space (New_L1_PA, True);
               UART.Put_String ("EL0: Map_User_Code_VA_4K failed" & ASCII.LF);
               return SWKT_Types.Null_Task;
            end if;

            Page_Off   := Page_Off + Page_Size;
            Total_Read := Total_Read + Filled;
         end;
      end loop;

      if Total_Read = 0 or else Entry_Off >= Total_Read then
         MMU.Free_User_Space (New_L1_PA, True);
         UART.Put_String ("EL0: empty image" & ASCII.LF);
         return SWKT_Types.Null_Task;
      end if;

      MMU.Broadcast_Icache_Flush;

      while Stk_VA < Load_Stack_Top loop
         declare
            Page_Addr : constant System.Address :=
              Heap.Alloc (Heap.High_Heap, Page_Size);
            Page_VA   : Unsigned_64;
            Page_PA   : Unsigned_64;
         begin
            if Page_Addr = System.Null_Address then
               MMU.Free_User_Space (New_L1_PA, True);
               UART.Put_String ("EL0: stack alloc failed" & ASCII.LF);
               return SWKT_Types.Null_Task;
            end if;

            Page_VA := Unsigned_64 (To_Integer (Page_Addr));
            Zero_Page (Page_VA);
            Asm ("dsb ishst", Clobber => "memory", Volatile => True);

            Page_PA := Page_VA - Kernel_VA_Base;
            if not MMU.Map_User_Data_VA_4K (New_L1_PA, Stk_VA, Page_PA) then
               Heap.Free (Page_Addr);
               MMU.Free_User_Space (New_L1_PA, True);
               UART.Put_String ("EL0: Map_User_Data_VA_4K failed" & ASCII.LF);
               return SWKT_Types.Null_Task;
            end if;
         end;

         Stk_VA := Stk_VA + Page_Size;
      end loop;

      Launch_TTBR0      := New_L1_PA;
      Launch_Code_Addr  := Load_Code_Base + Entry_Off;
      Launch_Stack_Base := Load_Stack_Base;
      Launch_Stack_Top  := Load_Stack_Top;

      return SWKT.Spawn
        (Entry_Addr => EL0_Task_Trampoline'Address,
         Arg        => Arg,
         Tier       => SWKT_Types.Tier_Heavy);
   end Spawn_EL0_Path;
end EL0_Entry;
