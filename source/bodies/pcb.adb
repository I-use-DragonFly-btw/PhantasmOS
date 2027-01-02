with System;
with System.Machine_Code;
with System.Storage_Elements;
with Interfaces;
with Heap;
with MMU;
with Pipes;
with Signals;
with SWKT;
with SWKT_Types;
with SWKT_Atomics;
with UART;
with VFS;
with Diagnostics;


package body PCB is
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;
   use Interfaces;
   use type System.Address;
   use type PCB.Process_State;
   use type PCB.FD_Kind;

   Max_CPUs        : constant := 8;
   Kernel_VA_Base  : constant Unsigned_64 := 16#FFFF_FFFC_0000_0000#;
   VA_Limit        : constant Unsigned_64 := Shift_Left (1, 34); -- 0x4_0000_0000
   Page_Size       : constant Unsigned_64 := 16#1000#;
   Page_Mask       : constant Unsigned_64 := Page_Size - 1;

   --  Store the forked child's initial Trap_Frame in the unused tail of its 4 KB PCB page
   --  (Process_Control_Block ends at 0x440; 0x600..0x71F is 16-byte aligned).
   Child_TF_Offset : constant Storage_Offset := 16#600#;

   type U64_Pair is array (0 .. 1) of Unsigned_64
     with Convention => C;

   function Pack_Dpx (R_Id, W_Id : Unsigned_32) return Unsigned_64 is
   begin
      return Unsigned_64 (R_Id) or Shift_Left (Unsigned_64 (W_Id), 32);
   end Pack_Dpx;

   function Unpack_Read_Id (Node_Id : Unsigned_64) return Unsigned_32 is
   begin
      return Unsigned_32 (Node_Id and 16#FFFF_FFFF#);
   end Unpack_Read_Id;

   function Unpack_Write_Id (Node_Id : Unsigned_64) return Unsigned_32 is
   begin
      return Unsigned_32 (Shift_Right (Node_Id, 32) and 16#FFFF_FFFF#);
   end Unpack_Write_Id;

   procedure Retain_FD (E : FD_Entry) is
   begin
      case E.Kind is
         when FD_Pipe_R =>
            Pipes.Add_Ref (Unpack_Read_Id (E.Node_Id), Add_Read => True, Add_Write => False);
         when FD_Pipe_W =>
            Pipes.Add_Ref (Unpack_Read_Id (E.Node_Id), Add_Read => False, Add_Write => True);
         when FD_Pipe_Dpx =>
            Pipes.Add_Ref (Unpack_Read_Id (E.Node_Id),  Add_Read => True,  Add_Write => False);
            Pipes.Add_Ref (Unpack_Write_Id (E.Node_Id), Add_Read => False, Add_Write => True);
         when FD_Pipe_Lpb =>
            Pipes.Add_Ref (Unpack_Read_Id (E.Node_Id), Add_Read => True, Add_Write => True);
         when others =>
            null;
      end case;
   end Retain_FD;

   procedure Release_FD (E : in out FD_Entry) is
   begin
      case E.Kind is
         when FD_Pipe_R =>
            Pipes.Release_Ref (Unpack_Read_Id (E.Node_Id), Dec_Read => True, Dec_Write => False);
         when FD_Pipe_W =>
            Pipes.Release_Ref (Unpack_Read_Id (E.Node_Id), Dec_Read => False, Dec_Write => True);
         when FD_Pipe_Dpx =>
            Pipes.Release_Ref (Unpack_Read_Id (E.Node_Id),  Dec_Read => True,  Dec_Write => False);
            Pipes.Release_Ref (Unpack_Write_Id (E.Node_Id), Dec_Read => False, Dec_Write => True);
         when FD_Pipe_Lpb =>
            Pipes.Release_Ref (Unpack_Read_Id (E.Node_Id), Dec_Read => True, Dec_Write => True);
         when others =>
            null;
      end case;

      E := (Kind => FD_None, Flags => 0, Offset => 0, Node_Id => 0);
   end Release_FD;

   procedure Release_All_FDs (Proc_Addr : System.Address) is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      for I in 0 .. Max_FDs - 1 loop
         if P.FDs (I).Kind /= FD_None then
            Release_FD (P.FDs (I));
         end if;
      end loop;
   end Release_All_FDs;

   function Find_Free_FD (P : Process_Control_Block) return Integer is
   begin
      for I in 0 .. Max_FDs - 1 loop
         if P.FDs (I).Kind = FD_None then
            return I;
         end if;
      end loop;
      return -1;
   end Find_Free_FD;

   procedure Find_Free_FD_Pair
     (P    : Process_Control_Block;
      FD_A : out Integer;
      FD_B : out Integer)
   is
   begin
      FD_A := -1;
      FD_B := -1;
      for I in 0 .. Max_FDs - 1 loop
         if P.FDs (I).Kind = FD_None then
            if FD_A < 0 then
               FD_A := I;
            else
               FD_B := I;
               return;
            end if;
         end if;
      end loop;
   end Find_Free_FD_Pair;

   function Compute_Sig_Q_Cap (Depth : Unsigned_32) return Unsigned_32 is
      D2 : constant Unsigned_64 := Unsigned_64 (Depth) * Unsigned_64 (Depth);
   begin
      if D2 >= Unsigned_64 (Sig_Queue_Root_Cap - 1) then
         return 1;
      end if;
      return Unsigned_32 (Unsigned_64 (Sig_Queue_Root_Cap) - D2);
   end Compute_Sig_Q_Cap;

   procedure Lock_Sig_Q (Lock_Addr : System.Address) is
      Val, Status : Unsigned_32;
   begin
      Asm (Template =>
             "1: ldaxr %w0, [%2]" & ASCII.LF &
             "   cbnz  %w0, 2f" & ASCII.LF &
             "   mov   %w0, #1" & ASCII.LF &
             "   stlxr %w1, %w0, [%2]" & ASCII.LF &
             "   cbnz  %w1, 1b" & ASCII.LF &
             "   b     3f" & ASCII.LF &
             "2: wfe" & ASCII.LF &
             "   b     1b" & ASCII.LF &
             "3:",
           Outputs  =>
             (Unsigned_32'Asm_Output ("=&r", Val),
              Unsigned_32'Asm_Output ("=&r", Status)),
           Inputs   => System.Address'Asm_Input ("r", Lock_Addr),
           Clobber  => "cc,memory",
           Volatile => True);
   end Lock_Sig_Q;

   procedure Unlock_Sig_Q (Lock_Addr : System.Address) is
   begin
      SWKT_Atomics.Store_Release_U32 (Lock_Addr, 0);
      Asm (Template => "sev", Volatile => True);
   end Unlock_Sig_Q;

   procedure Memset (Dest : System.Address; C : Integer; N : Unsigned_64)
     with Import,
          Convention    => C,
          External_Name => "memset";

   procedure Restore_EL0_Frame
     (TF         : System.Address;
      KStack_Top : Unsigned_64)
     with Import,
          Convention    => C,
          External_Name => "restore_el0_frame";

   type PCB_Ptr_Array is array (0 .. Max_CPUs - 1) of System.Address
     with Convention => C;

   --  Indexed by MPIDR_EL1.Aff0; zero = no user process running (kernel/idle)
   Current_PCBs : PCB_Ptr_Array := (others => System.Null_Address)
     with Export,
          Convention    => C,
          External_Name => "current_pcbs";

   type Proc_Slot_Array is array (0 .. Max_Procs - 1) of aliased Unsigned_64;
   Process_Table : Proc_Slot_Array := (others => 0);

   Next_PID : aliased Unsigned_64 := 1;

   function Align_Up_4K (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + Page_Mask) and not Page_Mask;
   end Align_Up_4K;

   function Alloc_PID return Unsigned_64 is
      PID, Next_Val : Unsigned_64;
      Status        : Unsigned_32;
   begin
      Asm (Template =>
             "1: ldaxr %0, [%3]" & ASCII.LF &
             "   add   %1, %0, #1" & ASCII.LF &
             "   stlxr %w2, %1, [%3]" & ASCII.LF &
             "   cbnz  %w2, 1b",
           Outputs  =>
             (Unsigned_64'Asm_Output ("=&r", PID),
              Unsigned_64'Asm_Output ("=&r", Next_Val),
              Unsigned_32'Asm_Output ("=&r", Status)),
           Inputs   =>
             System.Address'Asm_Input ("r", Next_PID'Address),
           Clobber  => "memory",
           Volatile => True);
      return PID;
   end Alloc_PID;

   function Register_PCB (Proc_Addr : System.Address) return Boolean is
      Val : constant Unsigned_64 := Unsigned_64 (To_Integer (Proc_Addr));
   begin
      for I in Process_Table'Range loop
         if Process_Table (I) = 0
           and then SWKT_Atomics.CAS_U64 (Process_Table (I)'Address, 0, Val)
         then
            return True;
         end if;
      end loop;
      return False;
   end Register_PCB;

   procedure Unregister_PCB (Proc_Addr : System.Address) is
      Val    : constant Unsigned_64 := Unsigned_64 (To_Integer (Proc_Addr));
      Unused : Boolean;
      pragma Unreferenced (Unused);
   begin
      for I in Process_Table'Range loop
         if Process_Table (I) = Val then
            Unused := SWKT_Atomics.CAS_U64 (Process_Table (I)'Address, Val, 0);
            return;
         end if;
      end loop;
   end Unregister_PCB;

   function Find_By_PID (PID : Unsigned_64) return System.Address is
   begin
      if PID = Invalid_PID then
         return System.Null_Address;
      end if;

      for I in Process_Table'Range loop
         declare
            Entry_Val : constant Unsigned_64 :=
              SWKT_Atomics.Load_Acquire_U64 (Process_Table (I)'Address);
         begin
            if Entry_Val /= 0 then
               declare
                  Addr : constant System.Address :=
                    To_Address (Integer_Address (Entry_Val));
                  P    : Process_Control_Block
                    with Import, Address => Addr;
               begin
                  if P.PID = PID and then P.State /= Proc_Unused then
                     return Addr;
                  end if;
               end;
            end if;
         end;
      end loop;

      return System.Null_Address;
   end Find_By_PID;

   function Find_By_Task (Task_H : System.Address) return System.Address is
      Key : constant Unsigned_64 := Unsigned_64 (To_Integer (Task_H));
   begin
      if Task_H = System.Null_Address then
         return System.Null_Address;
      end if;

      for I in Process_Table'Range loop
         declare
            Entry_Val : constant Unsigned_64 :=
              SWKT_Atomics.Load_Acquire_U64 (Process_Table (I)'Address);
         begin
            if Entry_Val /= 0 then
               declare
                  Addr : constant System.Address :=
                    To_Address (Integer_Address (Entry_Val));
                  P    : Process_Control_Block
                    with Import, Address => Addr;
               begin
                  if P.Task_Handle = Key
                    and then P.State /= Proc_Unused
                    and then P.State /= Proc_Zombie
                  then
                     return Addr;
                  end if;
               end;
            end if;
         end;
      end loop;

      return System.Null_Address;
   end Find_By_Task;

   procedure Reparent_Children (Parent_PID : Unsigned_64) is
   begin
      if Parent_PID = Invalid_PID then
         return;
      end if;

      for I in Process_Table'Range loop
         declare
            Entry_Val : constant Unsigned_64 :=
              SWKT_Atomics.Load_Acquire_U64 (Process_Table (I)'Address);
         begin
            if Entry_Val /= 0 then
               declare
                  Addr : constant System.Address :=
                    To_Address (Integer_Address (Entry_Val));
                  P    : Process_Control_Block
                    with Import, Address => Addr;
               begin
                  if P.State /= Proc_Unused and then P.PPID = Parent_PID then
                     P.PPID := Init_PID;
                  end if;
               end;
            end if;
         end;
      end loop;
   end Reparent_Children;

   procedure Copy_Bytes (Dst, Src, Len : Unsigned_64) is
      D : Unsigned_64 := Dst;
      S : Unsigned_64 := Src;
      N : Unsigned_64 := Len;
      B : Unsigned_32;
   begin
      if N = 0 then
         return;
      end if;

      Asm (Template =>
             "1: ldrb %w3, [%1], #1" & ASCII.LF &
             "   strb %w3, [%0], #1" & ASCII.LF &
             "   subs %2, %2, #1" & ASCII.LF &
             "   b.ne 1b",
           Outputs  =>
             (Unsigned_64'Asm_Output ("+r", D),
              Unsigned_64'Asm_Output ("+r", S),
              Unsigned_64'Asm_Output ("+r", N),
              Unsigned_32'Asm_Output ("=&r", B)),
           Clobber  => "cc,memory",
           Volatile => True);
   end Copy_Bytes;

   function Alloc_PCB (Parent_PID : Unsigned_64 := Invalid_PID)
     return System.Address
   is
      Raw : constant System.Address := Heap.Alloc (Heap.Low_Heap, Page_Size);
   begin
      if Raw = System.Null_Address then
         return System.Null_Address;
      end if;

      Memset (Raw, 0, Page_Size);

      declare
         P : Process_Control_Block
           with Import, Address => Raw;
      begin
         P.Depth     := 0;
         P.Sig_Q_Cap := Compute_Sig_Q_Cap (0);
         P.PID       := Alloc_PID;
         P.PPID      := Parent_PID;
         P.State     := Proc_Runnable;

         --  Pre-populate custom 6-channel FD table (Order A)
         P.FDs (FD_Num_Dev_In)   := (Kind => FD_Dev_In,   Flags => FD_Flag_Read,  Offset => 0, Node_Id => 0);
         P.FDs (FD_Num_Dev_Out)  := (Kind => FD_Dev_Out,  Flags => FD_Flag_Write, Offset => 0, Node_Id => 0);
         P.FDs (FD_Num_Prog_In)  := (Kind => FD_Prog_In,  Flags => FD_Flag_Read,  Offset => 0, Node_Id => 0);
         P.FDs (FD_Num_Prog_Out) := (Kind => FD_Prog_Out, Flags => FD_Flag_Write, Offset => 0, Node_Id => 0);
         P.FDs (FD_Num_Dev_Err)  := (Kind => FD_Dev_Err,  Flags => FD_Flag_Write, Offset => 0, Node_Id => 0);
         P.FDs (FD_Num_Prog_Err) := (Kind => FD_Prog_Err, Flags => FD_Flag_Write, Offset => 0, Node_Id => 0);
         P.WDir_Id := VFS.Root_Node;
      end;
      
      

      if not Register_PCB (Raw) then
         Heap.Free (Raw);
         return System.Null_Address;
      end if;

      return Raw;
   end Alloc_PCB;

   procedure On_Task_Switch
     (CPU_Idx : Unsigned_32;
      Task_H  : System.Address)
   is
      Proc_Addr : constant System.Address := Find_By_Task (Task_H);
   begin
      if Natural (CPU_Idx) >= Max_CPUs then
         return;
      end if;

      Current_PCBs (Natural (CPU_Idx)) := Proc_Addr;

      if Proc_Addr /= System.Null_Address then
         declare
            P : Process_Control_Block
              with Import, Address => Proc_Addr;
         begin
            if P.TTBR0_PA /= 0 then
               Asm (Template =>
                      "dsb ishst" & ASCII.LF &
                      "msr ttbr0_el1, %0" & ASCII.LF &
                      "isb" & ASCII.LF &
                      "tlbi vmalle1" & ASCII.LF &
                      "dsb ish" & ASCII.LF &
                      "isb",
                    Inputs   => Unsigned_64'Asm_Input ("r", P.TTBR0_PA),
                    Clobber  => "memory",
                    Volatile => True);
            end if;
         end;
      end if;
   end On_Task_Switch;

   procedure Sys_Exit_Impl
     (Proc_Addr : System.Address;
      Exit_Code : Integer_64)
   is
   begin
      if Proc_Addr /= System.Null_Address then
         declare
            P : Process_Control_Block
              with Import, Address => Proc_Addr;
         begin
            if P.PID = Init_PID then
               Diagnostics.Panic
                 (Code => "INIT_EXIT",
                  Arg  => Unsigned_64'Mod (Exit_Code),
                  Note => "Init process exited");
            end if;

            Release_All_FDs (Proc_Addr);
            Reparent_Children (P.PID);
            P.Exit_Code := Exit_Code;
            SWKT_Atomics.DSB_ISHST;
            P.State     := Proc_Zombie;
         end;
         Set_Current (Natural (SWKT.Current_CPU), System.Null_Address);
      end if;

      SWKT.Exit_Current;
      loop
         null;
      end loop;
   end Sys_Exit_Impl;
   
   function Sys_Shutdown_Impl
     (Proc_Addr : System.Address) return Integer_64
   is
      Saved_DAIF : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address then
         return -1;
      end if;

      Asm (Template => "mrs %0, daif",
           Outputs  => Unsigned_64'Asm_Output ("=r", Saved_DAIF),
           Volatile => True);
      Asm (Template => "msr daifset, #0xf",
           Clobber  => "memory",
           Volatile => True);

      --  PSCI_SYSTEM_OFF (0x8400_0008); use "smc #0" instead of "hvc #0" under EL3 firmware
      Asm (Template =>
             "movz w0, #0x0008" & ASCII.LF &
             "movk w0, #0x8400, lsl #16" & ASCII.LF &
             "hvc  #0",
           Clobber  => "x0,x1,x2,x3,memory",
           Volatile => True);

      Asm (Template => "msr daif, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Saved_DAIF),
           Clobber  => "memory",
           Volatile => True);
      return -1;
   end Sys_Shutdown_Impl;

   function Sys_Wait_Impl
     (Proc_Addr  : System.Address;
      Target_PID : Unsigned_64;
      Status_Ptr : Unsigned_64;
      Options    : Unsigned_64) return Integer_64
   is
      Parent     : Process_Control_Block
        with Import, Address => Proc_Addr;
      No_Hang    : constant Boolean := (Options and Wait_NoHang) /= 0;
      Has_Match  : Boolean;
      Zombie_Add : System.Address;
      Child_PID  : Unsigned_64;
      Child_Code : Integer_64;
      Child_L1   : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address then
         return -1;
      end if;

      if Status_Ptr /= 0 then
         if Status_Ptr > VA_Limit - 8 then
            return -1;
         end if;
      end if;

      loop
         Has_Match  := False;
         Zombie_Add := System.Null_Address;

         for I in Process_Table'Range loop
            declare
               Entry_Val : constant Unsigned_64 :=
                 SWKT_Atomics.Load_Acquire_U64 (Process_Table (I)'Address);
            begin
               if Entry_Val /= 0 then
                  declare
                     Addr : constant System.Address :=
                       To_Address (Integer_Address (Entry_Val));
                     C    : Process_Control_Block
                       with Import, Address => Addr;
                  begin
                     if C.State /= Proc_Unused
                       and then C.PPID = Parent.PID
                       and then (Target_PID = 0 or else C.PID = Target_PID)
                     then
                        Has_Match := True;
                        if C.State = Proc_Zombie then
                           Zombie_Add := Addr;
                           exit;
                        end if;
                     end if;
                  end;
               end if;
            end;
         end loop;

         if Zombie_Add /= System.Null_Address then
            declare
               C : Process_Control_Block
                 with Import, Address => Zombie_Add;
            begin
               Child_PID  := C.PID;
               Child_Code := C.Exit_Code;
               Child_L1   := C.TTBR0_PA;
            end;

            Unregister_PCB (Zombie_Add);
            if Child_L1 /= 0 then
               MMU.Free_User_Space (Child_L1, True);
            end if;
            Heap.Free (Zombie_Add);

            if Status_Ptr /= 0 then
               declare
                  Out_Status : Integer_64
                    with Import, Address => To_Address (Integer_Address (Status_Ptr));
               begin
                  Out_Status := Child_Code;
               end;
            end if;

            return Integer_64 (Child_PID);
         end if;

         if not Has_Match then
            return -1;
         end if;

         if No_Hang then
            SWKT.Yield;
            return 0;
         end if;

         SWKT.Yield;
      end loop;
   end Sys_Wait_Impl;

   function Sys_Read_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64;
      Buf_VA    : Unsigned_64;
      Len       : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      if Proc_Addr = System.Null_Address or else FD_Num >= Unsigned_64 (Max_FDs) then
         return -1;
      end if;

      if Len > 0 and then (Buf_VA = 0 or else Buf_VA >= VA_Limit or else Len > VA_Limit - Buf_VA) then
         return -1;
      end if;

      declare
         E : FD_Entry renames P.FDs (Natural (FD_Num));
      begin
         case E.Kind is
            when FD_Pipe_R | FD_Pipe_Lpb | FD_Pipe_Dpx =>
               if Len = 0 then
                  return 0;
               end if;
               return Pipes.Read (Unpack_Read_Id (E.Node_Id), Buf_VA, Len);

            when FD_Dev_In =>
               return UART.Read_Console (Buf_VA, Len, Raw_Mode => True);

            when FD_Prog_In =>
               return UART.Read_Console (Buf_VA, Len, Raw_Mode => False);
               
            when FD_VFS =>
               return VFS.Read (E.Node_Id, E.Offset, Buf_VA, Len);

            when others =>
               return -1;
         end case;
      end;
   end Sys_Read_Impl;

   function Sys_Write_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64;
      Buf_VA    : Unsigned_64;
      Len       : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      if Proc_Addr = System.Null_Address or else FD_Num >= Unsigned_64 (Max_FDs) then
         return -1;
      end if;

      if Len > 0 and then (Buf_VA = 0 or else Buf_VA >= VA_Limit or else Len > VA_Limit - Buf_VA) then
         return -1;
      end if;

      declare
         E : FD_Entry renames P.FDs (Natural (FD_Num));
      begin
         case E.Kind is
            when FD_Dev_Out | FD_Prog_Out | FD_Dev_Err | FD_Prog_Err =>
               if Len = 0 then
                  return 0;
               end if;
               for Off in 0 .. Len - 1 loop
                  declare
                     B : Unsigned_8
                       with Import,
                            Address => To_Address (Integer_Address (Buf_VA + Off));
                  begin
                     UART.Put_Char (Character'Val (Natural (B)));
                  end;
               end loop;
               return Integer_64 (Len);

            when FD_Pipe_W =>
               if Len = 0 then
                  return 0;
               end if;
               return Pipes.Write
                 (Unpack_Read_Id (E.Node_Id), Buf_VA, Len, Nonblock_If_Full => False);

            when FD_Pipe_Dpx =>
               if Len = 0 then
                  return 0;
               end if;
               return Pipes.Write
                 (Unpack_Write_Id (E.Node_Id), Buf_VA, Len, Nonblock_If_Full => False);

            when FD_Pipe_Lpb =>
               if Len = 0 then
                  return 0;
               end if;
               return Pipes.Write
                 (Unpack_Read_Id (E.Node_Id), Buf_VA, Len, Nonblock_If_Full => True);
                 
            when FD_VFS =>
               if (E.Flags and VFS.Open_Write) = 0 then
                  return -1;
               end if;
               return VFS.Write (E.Node_Id, E.Offset, Buf_VA, Len);

            when others =>
               return -1;
         end case;
      end;
   end Sys_Write_Impl;

   function Sys_Close_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      if Proc_Addr = System.Null_Address or else FD_Num >= Unsigned_64 (Max_FDs) then
         return -1;
      end if;

      if P.FDs (Natural (FD_Num)).Kind = FD_None then
         return -1;
      end if;

      Release_FD (P.FDs (Natural (FD_Num)));
      return 0;
   end Sys_Close_Impl;

   function Sys_Dup_Impl
     (Proc_Addr : System.Address;
      Old_FD    : Unsigned_64) return Integer_64
   is
      P      : Process_Control_Block
        with Import, Address => Proc_Addr;
      New_FD : Integer;
   begin
      if Proc_Addr = System.Null_Address or else Old_FD >= Unsigned_64 (Max_FDs) then
         return -1;
      end if;

      if P.FDs (Natural (Old_FD)).Kind = FD_None then
         return -1;
      end if;

      New_FD := Find_Free_FD (P);
      if New_FD < 0 then
         return -1;
      end if;

      P.FDs (New_FD) := P.FDs (Natural (Old_FD));
      Retain_FD (P.FDs (New_FD));
      return Integer_64 (New_FD);
   end Sys_Dup_Impl;

   function Sys_Dedup_Impl
     (Proc_Addr : System.Address;
      Keep_FD   : Unsigned_64) return Integer_64
   is
      P         : Process_Control_Block
        with Import, Address => Proc_Addr;
      Ref       : FD_Entry;
      Collapsed : Integer_64 := 0;
   begin
      if Proc_Addr = System.Null_Address or else Keep_FD >= Unsigned_64 (Max_FDs) then
         return -1;
      end if;

      Ref := P.FDs (Natural (Keep_FD));
      if Ref.Kind = FD_None then
         return -1;
      end if;

      for I in 0 .. Max_FDs - 1 loop
         if I /= Natural (Keep_FD)
           and then P.FDs (I).Kind = Ref.Kind
           and then P.FDs (I).Flags = Ref.Flags
           and then P.FDs (I).Node_Id = Ref.Node_Id
         then
            Release_FD (P.FDs (I));
            Collapsed := Collapsed + 1;
         end if;
      end loop;

      return Collapsed;
   end Sys_Dedup_Impl;

   function Sys_Spxpipe_Impl
     (Proc_Addr : System.Address;
      FDs_Ptr   : Unsigned_64) return Integer_64
   is
      P          : Process_Control_Block
        with Import, Address => Proc_Addr;
      R_FD, W_FD : Integer;
      Ring_Id    : Unsigned_32;
   begin
      if Proc_Addr = System.Null_Address
        or else FDs_Ptr = 0
        or else (FDs_Ptr and 7) /= 0
        or else FDs_Ptr > VA_Limit - 16
      then
         return -1;
      end if;

      Find_Free_FD_Pair (P, R_FD, W_FD);
      if R_FD < 0 or else W_FD < 0 then
         return -1;
      end if;

      Ring_Id := Pipes.Alloc_Pipe (Init_Readers => 1, Init_Writers => 1);
      if Ring_Id = 0 then
         return -1;
      end if;

      P.FDs (R_FD) :=
        (Kind => FD_Pipe_R, Flags => FD_Flag_Read, Offset => 0, Node_Id => Unsigned_64 (Ring_Id));
      P.FDs (W_FD) :=
        (Kind => FD_Pipe_W, Flags => FD_Flag_Write, Offset => 0, Node_Id => Unsigned_64 (Ring_Id));

      declare
         Out_FDs : U64_Pair
           with Import, Address => To_Address (Integer_Address (FDs_Ptr));
      begin
         Out_FDs (0) := Unsigned_64 (R_FD);
         Out_FDs (1) := Unsigned_64 (W_FD);
      end;

      return 0;
   end Sys_Spxpipe_Impl;

   function Sys_Dpxpipe_Impl
     (Proc_Addr : System.Address;
      FDs_Ptr   : Unsigned_64) return Integer_64
   is
      P          : Process_Control_Block
        with Import, Address => Proc_Addr;
      FD_A, FD_B : Integer;
      Ring_AB    : Unsigned_32;
      Ring_BA    : Unsigned_32;
   begin
      if Proc_Addr = System.Null_Address
        or else FDs_Ptr = 0
        or else (FDs_Ptr and 7) /= 0
        or else FDs_Ptr > VA_Limit - 16
      then
         return -1;
      end if;

      Find_Free_FD_Pair (P, FD_A, FD_B);
      if FD_A < 0 or else FD_B < 0 then
         return -1;
      end if;

      Ring_AB := Pipes.Alloc_Pipe (Init_Readers => 1, Init_Writers => 1);
      if Ring_AB = 0 then
         return -1;
      end if;

      Ring_BA := Pipes.Alloc_Pipe (Init_Readers => 1, Init_Writers => 1);
      if Ring_BA = 0 then
         Pipes.Release_Ref (Ring_AB, Dec_Read => True, Dec_Write => True);
         return -1;
      end if;

      P.FDs (FD_A) :=
        (Kind    => FD_Pipe_Dpx,
         Flags   => FD_Flag_RW,
         Offset  => 0,
         Node_Id => Pack_Dpx (Ring_AB, Ring_BA));
      P.FDs (FD_B) :=
        (Kind    => FD_Pipe_Dpx,
         Flags   => FD_Flag_RW,
         Offset  => 0,
         Node_Id => Pack_Dpx (Ring_BA, Ring_AB));

      declare
         Out_FDs : U64_Pair
           with Import, Address => To_Address (Integer_Address (FDs_Ptr));
      begin
         Out_FDs (0) := Unsigned_64 (FD_A);
         Out_FDs (1) := Unsigned_64 (FD_B);
      end;

      return 0;
   end Sys_Dpxpipe_Impl;

   function Sys_Lpbpipe_Impl
     (Proc_Addr : System.Address) return Integer_64
   is
      P      : Process_Control_Block
        with Import, Address => Proc_Addr;
      FD_L   : Integer;
      Ring_L : Unsigned_32;
   begin
      if Proc_Addr = System.Null_Address then
         return -1;
      end if;

      FD_L := Find_Free_FD (P);
      if FD_L < 0 then
         return -1;
      end if;

      Ring_L := Pipes.Alloc_Pipe (Init_Readers => 1, Init_Writers => 1);
      if Ring_L = 0 then
         return -1;
      end if;

      P.FDs (FD_L) :=
        (Kind    => FD_Pipe_Lpb,
         Flags   => FD_Flag_RW,
         Offset  => 0,
         Node_Id => Unsigned_64 (Ring_L));

      return Integer_64 (FD_L);
   end Sys_Lpbpipe_Impl;
   
   function Valid_User_Buf (VA : Unsigned_64; Len : Unsigned_64) return Boolean is
   begin
      if Len = 0 then
         return True;
      end if;
      if VA = 0 or else VA >= VA_Limit then
         return False;
      end if;
      return Len <= VA_Limit - VA;
   end Valid_User_Buf;

   function Sys_Open_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Flags     : Unsigned_64) return Integer_64
   is
      P       : Process_Control_Block
        with Import, Address => Proc_Addr;
      FD_Slot : Integer;
      Node_Id : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
      then
         return -1;
      end if;

      FD_Slot := Find_Free_FD (P);
      if FD_Slot < 0 then
         return -1;
      end if;

      Node_Id := VFS.Open
        (P.WDir_Id,
         To_Address (Integer_Address (Path_VA)),
         Path_Len,
         Unsigned_32 (Flags));
      if Node_Id = VFS.Invalid_Node then
         return -1;
      end if;

      P.FDs (FD_Slot) :=
        (Kind    => FD_VFS,
         Flags   => Unsigned_32 (Flags),
         Offset  => 0,
         Node_Id => Node_Id);
      return Integer_64 (FD_Slot);
   end Sys_Open_Impl;

   function Sys_Lseek_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64;
      Offset    : Integer_64;
      Whence    : Unsigned_64) return Integer_64
   is
      P      : Process_Control_Block
        with Import, Address => Proc_Addr;
      Base   : Integer_64;
      Target : Integer_64;
   begin
      if Proc_Addr = System.Null_Address or else FD_Num >= Unsigned_64 (Max_FDs) then
         return -1;
      end if;

      declare
         E : FD_Entry renames P.FDs (Natural (FD_Num));
      begin
         if E.Kind /= FD_VFS then
            return -1;
         end if;

         case Whence is
            when VFS.Seek_Set => Base := 0;
            when VFS.Seek_Cur => Base := Integer_64 (E.Offset);
            when VFS.Seek_End => Base := Integer_64 (VFS.File_Size (E.Node_Id));
            when others       => return -1;
         end case;

         Target := Base + Offset;
         if Target < 0 or else Target > Integer_64 (VFS.Max_File_Bytes) then
            return -1;
         end if;

         E.Offset := Unsigned_64 (Target);
         return Target;
      end;
   end Sys_Lseek_Impl;

   function Sys_Mkdir_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
      M : constant Unsigned_32 :=
        (if Mode = 0 then VFS.Default_Dir_Mode else Unsigned_32 (Mode));
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
      then
         return -1;
      end if;
      return VFS.Mkdir (P.WDir_Id, To_Address (Integer_Address (Path_VA)), Path_Len, M);
   end Sys_Mkdir_Impl;

   function Sys_Mkfil_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
      M : constant Unsigned_32 :=
        (if Mode = 0 then VFS.Default_File_Mode else Unsigned_32 (Mode));
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
      then
         return -1;
      end if;
      return VFS.Mkfil (P.WDir_Id, To_Address (Integer_Address (Path_VA)), Path_Len, M);
   end Sys_Mkfil_Impl;

   function Sys_Setwdir_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64) return Integer_64
   is
      P  : Process_Control_Block
        with Import, Address => Proc_Addr;
      Id : Unsigned_64;
      use type VFS.Node_Kind;
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
      then
         return -1;
      end if;

      Id := VFS.Resolve (P.WDir_Id, To_Address (Integer_Address (Path_VA)), Path_Len);
      if Id = VFS.Invalid_Node or else VFS.Get_Kind (Id) /= VFS.Node_Dir then
         return -1;
      end if;

      P.WDir_Id := Id;
      return 0;
   end Sys_Setwdir_Impl;

   function Sys_Chattrs_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
      then
         return -1;
      end if;
      return VFS.Set_Attrs
        (P.WDir_Id, To_Address (Integer_Address (Path_VA)), Path_Len, Unsigned_32 (Mode));
   end Sys_Chattrs_Impl;

   function Sys_Getattrs_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Out_VA    : Unsigned_64) return Integer_64
   is
      P     : Process_Control_Block
        with Import, Address => Proc_Addr;
      Attrs : VFS.Attrs_Record;
      Res   : Integer_64;
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
        or else Out_VA = 0
        or else (Out_VA and 7) /= 0
        or else Out_VA > VA_Limit - 24
      then
         return -1;
      end if;

      Res := VFS.Get_Attrs
        (P.WDir_Id, To_Address (Integer_Address (Path_VA)), Path_Len, Attrs);
      if Res /= 0 then
         return -1;
      end if;

      declare
         Dst : VFS.Attrs_Record
           with Import, Address => To_Address (Integer_Address (Out_VA));
      begin
         Dst := Attrs;
      end;
      return 0;
   end Sys_Getattrs_Impl;

   function Sys_Unlink_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
      then
         return -1;
      end if;
      return VFS.Unlink (P.WDir_Id, To_Address (Integer_Address (Path_VA)), Path_Len);
   end Sys_Unlink_Impl;
   
   function Sys_Dirlist_Impl
     (Proc_Addr   : System.Address;
      Path_VA     : Unsigned_64;
      Path_Len    : Unsigned_64;
      Buf_VA      : Unsigned_64;
      Max_Entries : Unsigned_64) return Integer_64
   is
      P           : Process_Control_Block
        with Import, Address => Proc_Addr;
      Path_Addr   : System.Address := System.Null_Address;
      Total_Bytes : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address then
         return -1;
      end if;

      --  (0, 0) lists top-level roots; mismatched (ptr, len) is rejected
      if Path_Len = 0 then
         if Path_VA /= 0 then
            return -1;
         end if;
      else
         if not Valid_User_Buf (Path_VA, Path_Len) then
            return -1;
         end if;
         Path_Addr := To_Address (Integer_Address (Path_VA));
      end if;

      if Max_Entries > 0 then
         if Max_Entries > VA_Limit / VFS.Dir_Entry_Size then
            return -1;
         end if;
         Total_Bytes := Max_Entries * VFS.Dir_Entry_Size;
         if Buf_VA = 0
           or else (Buf_VA and 7) /= 0
           or else not Valid_User_Buf (Buf_VA, Total_Bytes)
         then
            return -1;
         end if;
      end if;

      return VFS.Dir_List (P.WDir_Id, Path_Addr, Path_Len, Buf_VA, Max_Entries);
   end Sys_Dirlist_Impl;

   function Sys_Getwdir_Impl
     (Proc_Addr : System.Address;
      Buf_VA    : Unsigned_64;
      Buf_Len   : Unsigned_64) return Integer_64
   is
      P : Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      if Proc_Addr = System.Null_Address
        or else Buf_VA = 0
        or else Buf_Len = 0
        or else not Valid_User_Buf (Buf_VA, Buf_Len)
      then
         return -1;
      end if;

      return VFS.Get_WDir (P.WDir_Id, Buf_VA, Buf_Len);
   end Sys_Getwdir_Impl;

   function Sys_Regfs_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      FS_Kind   : Unsigned_64;
      Mode      : Unsigned_64;
      Flags     : Unsigned_64) return Integer_64
   is
      P       : Process_Control_Block
        with Import, Address => Proc_Addr;
      M       : Unsigned_32;
      Node_Id : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address
        or else Path_Len = 0
        or else not Valid_User_Buf (Path_VA, Path_Len)
        or else FS_Kind > Unsigned_64 (Unsigned_32'Last)
        or else Mode > Unsigned_64 (Unsigned_32'Last)
        or else Flags > Unsigned_64 (Unsigned_32'Last)
      then
         return -1;
      end if;

      M := (if Mode = 0 then VFS.Default_Dir_Mode else Unsigned_32 (Mode));

      Node_Id := VFS.Register_FS
        (P.WDir_Id,
         To_Address (Integer_Address (Path_VA)),
         Path_Len,
         Unsigned_32 (FS_Kind),
         M,
         Unsigned_32 (Flags));

      return (if Node_Id = VFS.Invalid_Node then -1 else Integer_64 (Node_Id));
   end Sys_Regfs_Impl;

   function Sys_Setheap_Impl
     (Proc_Addr : System.Address;
      New_End   : Unsigned_64) return Unsigned_64
   is
      P             : Process_Control_Block
        with Import, Address => Proc_Addr;
      Target_Mapped : Unsigned_64;
      Page_Addr     : System.Address;
      Page_PA       : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address or else P.Brk_Base = 0 then
         return 0;
      end if;

      if New_End = 0 or else New_End = P.User_Brk then
         return P.User_Brk;
      end if;

      if New_End < P.Brk_Base or else New_End > Default_Brk_Max then
         return P.User_Brk;
      end if;

      --  Shrinking or growing within already-mapped pages
      if New_End <= P.Brk_Mapped then
         P.User_Brk := New_End;
         return New_End;
      end if;

      Target_Mapped := Align_Up_4K (New_End);
      while P.Brk_Mapped < Target_Mapped loop
         Page_Addr := Heap.Alloc (Heap.High_Heap, Page_Size);
         if Page_Addr = System.Null_Address then
            return P.User_Brk;
         end if;

         --  Zero page before publishing PTE so EL0 never sees stale kernel data
         Memset (Page_Addr, 0, Page_Size);
         Asm ("dsb ishst", Clobber => "memory", Volatile => True);

         Page_PA := Unsigned_64 (To_Integer (Page_Addr)) - Kernel_VA_Base;
         if not MMU.Map_User_Data_VA_4K (P.TTBR0_PA, P.Brk_Mapped, Page_PA) then
            Heap.Free (Page_Addr);
            return P.User_Brk;
         end if;

         P.Brk_Mapped := P.Brk_Mapped + Page_Size;
      end loop;

      Asm ("dsb ishst" & ASCII.LF & "isb",
           Clobber  => "memory",
           Volatile => True);

      P.User_Brk := New_End;
      return New_End;
   end Sys_Setheap_Impl;

   procedure Fork_Child_Trampoline (Child_Addr : System.Address) is
      Unused_DAIF : Unsigned_64;
      pragma Unreferenced (Unused_DAIF);
      Cur_Task    : constant SWKT_Types.Task_Handle := SWKT.Current_Task;
      CPU         : constant SWKT_Types.CPU_ID      := SWKT.Current_CPU;
      P           : Process_Control_Block
        with Import, Address => Child_Addr;
      T           : SWKT_Types.TCB
        with Import, Address => Cur_Task;
   begin
      --  eret in Restore_EL0_Frame restores PSTATE.DAIF from TF.SPSR_EL1
      Unused_DAIF := SWKT_Atomics.Save_And_Mask_IRQ;

      P.Task_Handle := Unsigned_64 (To_Integer (Cur_Task));
      P.KStack_Top  := (T.Stack_Base + T.Stack_Size) and not 16#F#;
      P.State       := Proc_Running;
      Set_Current (Natural (CPU), Child_Addr);

      Asm (Template =>
             "dsb ishst" & ASCII.LF &
             "msr ttbr0_el1, %0" & ASCII.LF &
             "isb" & ASCII.LF &
             "tlbi vmalle1" & ASCII.LF &
             "dsb ish" & ASCII.LF &
             "isb",
           Inputs   => Unsigned_64'Asm_Input ("r", P.TTBR0_PA),
           Clobber  => "memory",
           Volatile => True);

      Restore_EL0_Frame (P.Trap_Frame, P.KStack_Top);
   end Fork_Child_Trampoline;

   function Sys_Fork_Impl (Proc_Addr : System.Address) return Integer_64 is
      Parent        : Process_Control_Block
        with Import, Address => Proc_Addr;
      Child_L1_PA   : Unsigned_64;
      Child_Addr    : System.Address;
      Child_PID     : Unsigned_64;
      Child_TF_Addr : System.Address;
      Child_Task    : SWKT_Types.Task_Handle;
   begin
      if Proc_Addr = System.Null_Address
        or else Parent.Trap_Frame = System.Null_Address
      then
         return -1;
      end if;

      if Parent.Task_Handle = 0 then
         Parent.Task_Handle := Unsigned_64 (To_Integer (SWKT.Current_Task));
      end if;

      Child_L1_PA := MMU.Clone_User_Space (Parent.TTBR0_PA);
      if Child_L1_PA = 0 then
         return -1;
      end if;

      Child_Addr := Alloc_PCB (Parent.PID);
      if Child_Addr = System.Null_Address then
         MMU.Free_User_Space (Child_L1_PA, True);
         return -1;
      end if;

      Child_TF_Addr := Child_Addr + Child_TF_Offset;

      declare
         Child    : Process_Control_Block
           with Import, Address => Child_Addr;
         Child_TF : Trap_Frame_Record
           with Import, Address => Child_TF_Addr;
      begin
         Child_PID         := Child.PID;
         Child.TTBR0_PA    := Child_L1_PA;
         Child.UStack_Base := Parent.UStack_Base;
         Child.UStack_Top  := Parent.UStack_Top;
         Child.User_Brk    := Parent.User_Brk;
         Child.User_Entry  := Parent.User_Entry;
         Child.Brk_Base    := Parent.Brk_Base;
         Child.Brk_Mapped  := Parent.Brk_Mapped;
         Child.Sig_Mask    := Parent.Sig_Mask;
         Child.Sig_Pending := 0;

         Child.Depth       := Parent.Depth + 1;
         Child.Sig_Q_Cap   := Compute_Sig_Q_Cap (Child.Depth);
         Child.Sig_Q_Head  := 0;
         Child.Sig_Q_Tail  := 0;
         Child.Sig_Q_Count := 0;
         Child.Sig_Q_Lock  := 0;

         for I in 0 .. Max_Signals - 1 loop
            Child.Sig_Handlers (I) := Parent.Sig_Handlers (I);
         end loop;
         
         Child.WDir_Id := Parent.WDir_Id;

         for I in 0 .. Max_FDs - 1 loop
            Child.FDs (I) := Parent.FDs (I);
            Retain_FD (Child.FDs (I));
         end loop;

         Copy_Bytes
           (Unsigned_64 (To_Integer (Child_TF_Addr)),
            Unsigned_64 (To_Integer (Parent.Trap_Frame)),
            Trap_Frame_Size);
         Child_TF.X (0) := 0; -- Child returns 0 from fork

         Child.Trap_Frame := Child_TF_Addr;
         Child.State      := Proc_Runnable;

         --  Publish Child and Child_TF before Spawn can place it on an idle core
         SWKT_Atomics.DSB_ISHST;

         Child_Task :=
           SWKT.Spawn
             (Entry_Addr => Fork_Child_Trampoline'Address,
              Arg        => Unsigned_64 (To_Integer (Child_Addr)),
              Tier       => SWKT_Types.Tier_Heavy,
              User_TTBR0 => Child_L1_PA);

         if Child_Task = SWKT_Types.Null_Task then
            Release_All_FDs (Child_Addr);
            Unregister_PCB (Child_Addr);
            Heap.Free (Child_Addr);
            MMU.Free_User_Space (Child_L1_PA, True);
            return -1;
         end if;

         return Integer_64 (Child_PID);
      end;
   end Sys_Fork_Impl;

   --  Builds a new user space from a VFS executable path before committing TTBR0
   function Sys_Exec_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Entry_Off : Unsigned_64;
      Arg       : Unsigned_64;
      Args_VA   : Unsigned_64;
      Args_Len  : Unsigned_64) return Unsigned_64
   is
      use type VFS.Node_Kind;

      P             : Process_Control_Block
        with Import, Address => Proc_Addr;
      Max_Code      : constant Unsigned_64 :=
        Exec_Stack_Base - Exec_Code_Base - Page_Size;
      Max_Exec_Args : constant Unsigned_64 := 1024;
      Attrs         : VFS.Attrs_Record;
      Node_Id       : Unsigned_64;
      Image_Len     : Unsigned_64;
      New_L1_PA     : Unsigned_64;
      Old_L1_PA     : Unsigned_64;
      File_Off      : Unsigned_64 := 0;
      Page_Off      : Unsigned_64 := 0;
      Total_Read    : Unsigned_64 := 0;
      Stk_VA        : Unsigned_64 := Exec_Stack_Base;
      Child_Args_VA : Unsigned_64 := 0;
      Child_SP      : Unsigned_64 := Exec_Stack_Top;
      Cur_Task      : constant SWKT_Types.Task_Handle := SWKT.Current_Task;
   begin
      if Proc_Addr = System.Null_Address
        or else P.Trap_Frame = System.Null_Address
        or else Path_VA = 0
        or else Path_Len = 0
        or else Path_Len > Unsigned_64 (VFS.Max_Path_Len)
        or else not Valid_User_Buf (Path_VA, Path_Len)
        or else (Entry_Off and 3) /= 0
      then
         return Unsigned_64'Last;
      end if;

      if Args_Len = 0 then
         if Args_VA /= 0 then
            return Unsigned_64'Last;
         end if;
      elsif Args_Len > Max_Exec_Args
        or else Args_VA = 0
        or else not Valid_User_Buf (Args_VA, Args_Len)
      then
         return Unsigned_64'Last;
      end if;

      if VFS.Get_Attrs
           (P.WDir_Id,
            To_Address (Integer_Address (Path_VA)),
            Path_Len,
            Attrs) /= 0
      then
         return Unsigned_64'Last;
      end if;

      if Attrs.Kind /= VFS.Node_File
        or else (Attrs.Mode and Shift_Left (VFS.Perm_X, VFS.Shift_Owner)) = 0
      then
         return Unsigned_64'Last;
      end if;

      Node_Id := VFS.Open
        (P.WDir_Id,
         To_Address (Integer_Address (Path_VA)),
         Path_Len,
         VFS.Open_Read);
      if Node_Id = VFS.Invalid_Node then
         return Unsigned_64'Last;
      end if;

      Image_Len := VFS.File_Size (Node_Id);
      if Image_Len = 0
        or else Entry_Off >= Image_Len
        or else Image_Len > Max_Code
        or else Align_Up_4K (Image_Len) > Max_Code
      then
         return Unsigned_64'Last;
      end if;

      New_L1_PA := MMU.Create_User_L1;
      if New_L1_PA = 0 then
         return Unsigned_64'Last;
      end if;

      --  Load code pages from VFS (RO + EL0 X + PXN)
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
               return Unsigned_64'Last;
            end if;

            Memset (Page_Addr, 0, Page_Size);
            Page_VA := Unsigned_64 (To_Integer (Page_Addr));

            while Filled < Page_Size and then File_Off < Image_Len loop
               Got := VFS.Read (Node_Id, File_Off, Page_VA + Filled, Page_Size - Filled);
               if Got < 0 then
                  Heap.Free (Page_Addr);
                  MMU.Free_User_Space (New_L1_PA, True);
                  return Unsigned_64'Last;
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
                     (New_L1_PA, Exec_Code_Base + Page_Off, Page_PA)
            then
               Heap.Free (Page_Addr);
               MMU.Free_User_Space (New_L1_PA, True);
               return Unsigned_64'Last;
            end if;

            Page_Off   := Page_Off + Page_Size;
            Total_Read := Total_Read + Filled;
         end;
      end loop;

      if Total_Read = 0 or else Entry_Off >= Total_Read then
         MMU.Free_User_Space (New_L1_PA, True);
         return Unsigned_64'Last;
      end if;

      MMU.Broadcast_Icache_Flush;

      --  Allocate fresh user stack (RW + UXN + PXN); copy args onto top page
      while Stk_VA < Exec_Stack_Top loop
         declare
            Page_Addr : constant System.Address :=
              Heap.Alloc (Heap.High_Heap, Page_Size);
            Page_VA   : Unsigned_64;
            Page_PA   : Unsigned_64;
         begin
            if Page_Addr = System.Null_Address then
               MMU.Free_User_Space (New_L1_PA, True);
               return Unsigned_64'Last;
            end if;

            Memset (Page_Addr, 0, Page_Size);
            Page_VA := Unsigned_64 (To_Integer (Page_Addr));

            if Args_Len > 0 and then Stk_VA + Page_Size = Exec_Stack_Top then
               declare
                  Aligned_Len : constant Unsigned_64 := (Args_Len + 15) and not 16#F#;
                  Copy_Off    : constant Unsigned_64 := Page_Size - Aligned_Len;
               begin
                  for I in 0 .. Args_Len - 1 loop
                     declare
                        Src : Unsigned_8
                          with Import,
                               Address => To_Address (Integer_Address (Args_VA + I));
                        Dst : Unsigned_8
                          with Import,
                               Address => To_Address (Integer_Address (Page_VA + Copy_Off + I));
                     begin
                        Dst := Src;
                     end;
                  end loop;
                  Child_Args_VA := Exec_Stack_Top - Aligned_Len;
                  Child_SP      := Exec_Stack_Top - Aligned_Len;
               end;
            end if;

            Asm ("dsb ishst", Clobber => "memory", Volatile => True);

            Page_PA := Page_VA - Kernel_VA_Base;
            if not MMU.Map_User_Data_VA_4K (New_L1_PA, Stk_VA, Page_PA) then
               Heap.Free (Page_Addr);
               MMU.Free_User_Space (New_L1_PA, True);
               return Unsigned_64'Last;
            end if;
         end;

         Stk_VA := Stk_VA + Page_Size;
      end loop;

      --  Commit point: swap TTBR0_EL1 and reset process memory/signal state
      Old_L1_PA := P.TTBR0_PA;
      Asm (Template =>
             "dsb ishst" & ASCII.LF &
             "msr ttbr0_el1, %0" & ASCII.LF &
             "isb" & ASCII.LF &
             "tlbi vmalle1" & ASCII.LF &
             "dsb ish" & ASCII.LF &
             "isb",
           Inputs   => Unsigned_64'Asm_Input ("r", New_L1_PA),
           Clobber  => "memory",
           Volatile => True);

      P.TTBR0_PA    := New_L1_PA;
      P.UStack_Base := Exec_Stack_Base;
      P.UStack_Top  := Exec_Stack_Top;
      P.User_Entry  := Exec_Code_Base + Entry_Off;
      P.Brk_Base    := Default_Brk_Base;
      P.Brk_Mapped  := Default_Brk_Base;
      P.User_Brk    := Default_Brk_Base;
      P.Sig_Pending := 0;
      P.Sig_Q_Head  := 0;
      P.Sig_Q_Tail  := 0;
      P.Sig_Q_Count := 0;

      if Cur_Task /= SWKT_Types.Null_Task then
         declare
            Cur_T : SWKT_Types.TCB
              with Import, Address => Cur_Task;
         begin
            Cur_T.User_TTBR0 := New_L1_PA;
         end;
      end if;

      for I in 0 .. Max_Signals - 1 loop
         if P.Sig_Handlers (I) > 1 then
            P.Sig_Handlers (I) := 0;
         end if;
      end loop;

      MMU.Free_User_Space (Old_L1_PA, True);

      Memset (P.Trap_Frame, 0, Trap_Frame_Size);
      declare
         TF : Trap_Frame_Record
           with Import, Address => P.Trap_Frame;
      begin
         TF.X (0)    := Arg;
         TF.X (1)    := Child_Args_VA;
         TF.X (2)    := Args_Len;
         TF.SP_EL0   := Child_SP;
         TF.ELR_EL1  := P.User_Entry;
         TF.SPSR_EL1 := 0; -- EL0t, DAIF unmasked
      end;

      return Arg;
   end Sys_Exec_Impl;

   function Sys_Sigreg_Impl
     (Proc_Addr : System.Address;
      Sig_Num   : Unsigned_64;
      Handler   : Unsigned_64) return Integer_64
   is
      P        : Process_Control_Block
        with Import, Address => Proc_Addr;
      Sig_U32  : constant Unsigned_32 := Unsigned_32 (Sig_Num);
      Old_Hand : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address
        or else not Signals.Is_Valid (Sig_U32)
      then
         return -1;
      end if;

      if Handler = 1 and then not Signals.Is_Ignorable (Sig_U32) then
         return -1;
      end if;

      if Handler > 1 then
         if not Signals.Is_Catchable (Sig_U32)
           or else Handler >= VA_Limit
           or else (Handler and 3) /= 0
         then
            return -1;
         end if;
      end if;

      Old_Hand := P.Sig_Handlers (Natural (Sig_Num));
      P.Sig_Handlers (Natural (Sig_Num)) := Handler;
      return Integer_64 (Old_Hand);
   end Sys_Sigreg_Impl;

   function Sys_Sigqueue_Impl
     (Target_PID : Unsigned_64;
      Sig_Num    : Unsigned_64;
      Value      : Unsigned_64) return Integer_64
   is
      Target    : constant System.Address := Find_By_PID (Target_PID);
      Wake_Task : Unsigned_64 := 0;
      Unused    : Boolean;
      pragma Unreferenced (Unused);
   begin
      if Target = System.Null_Address
        or else not Signals.Is_Valid (Unsigned_32 (Sig_Num))
      then
         return -1;
      end if;

      --  SIGRET is uncatchable and unignorable: resume directly without
      --  consuming a Sig_Queue slot so retries cannot flood or livelock.
      if Unsigned_32 (Sig_Num) = Signals.SIGRET then
         declare
            P : Process_Control_Block
              with Import, Address => Target;
         begin
            Lock_Sig_Q (P.Sig_Q_Lock'Address);
            if P.State = Proc_Blocked then
               P.State   := Proc_Runnable;
               Wake_Task := P.Task_Handle;
            end if;
            Unlock_Sig_Q (P.Sig_Q_Lock'Address);
         end;

         if Wake_Task /= 0 then
            Unused := SWKT.Wakeup (To_Address (Integer_Address (Wake_Task)));
         end if;

         return 0;
      end if;

      declare
         P : Process_Control_Block
           with Import, Address => Target;
      begin
         Lock_Sig_Q (P.Sig_Q_Lock'Address);
         if P.Sig_Q_Count >= P.Sig_Q_Cap then
            Unlock_Sig_Q (P.Sig_Q_Lock'Address);
            return -1; -- Queue full for this process's descendance depth
         end if;

         P.Sig_Queue (Natural (P.Sig_Q_Tail)) :=
           (Sig   => Unsigned_32 (Sig_Num),
            Pad   => 0,
            Value => Value);
         P.Sig_Q_Tail  := (P.Sig_Q_Tail + 1) mod Unsigned_32 (Sig_Queue_Root_Cap);
         P.Sig_Q_Count := P.Sig_Q_Count + 1;

         --  Wake a stopped process immediately on SIGKILL
         if Unsigned_32 (Sig_Num) = Signals.SIGKILL
           and then P.State = Proc_Blocked
         then
            P.State   := Proc_Runnable;
            Wake_Task := P.Task_Handle;
         end if;
         Unlock_Sig_Q (P.Sig_Q_Lock'Address);
      end;

      if Wake_Task /= 0 then
         Unused := SWKT.Wakeup (To_Address (Integer_Address (Wake_Task)));
      end if;

      return 0;
   end Sys_Sigqueue_Impl;

   function Sys_Sigret_Impl (Proc_Addr : System.Address) return Integer_64 is
      P        : Process_Control_Block
        with Import, Address => Proc_Addr;
      TF       : Trap_Frame_Record
        with Import, Address => P.Trap_Frame;
      Frame_VA : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address
        or else P.Trap_Frame = System.Null_Address
      then
         return -1;
      end if;

      Frame_VA := TF.SP_EL0;
      if Frame_VA = 0
        or else (Frame_VA and 15) /= 0
        or else Frame_VA > VA_Limit - Sig_Frame_Size
      then
         return -1;
      end if;

      declare
         SF : Sig_Frame_Record
           with Import, Address => To_Address (Integer_Address (Frame_VA));
      begin
         Copy_Bytes
           (Unsigned_64 (To_Integer (P.Trap_Frame)),
            Unsigned_64 (To_Integer (SF.Saved_TF'Address)),
            Trap_Frame_Size);
         P.Sig_Mask := SF.Saved_Mask;
      end;

      return Integer_64 (TF.X (0));
   end Sys_Sigret_Impl;

   --  0x0A: sys_sig(target_pid, sig_num) — sends sig_num via unified queue
   function Sys_Sig_Impl
     (Target_PID : Unsigned_64;
      Sig_Num    : Unsigned_64) return Integer_64
   is
   begin
      return Sys_Sigqueue_Impl (Target_PID, Sig_Num, 0);
   end Sys_Sig_Impl;

   --  Call right before returning to EL0 in vectors.S
   procedure Check_Pending_Signals (Proc_Addr : System.Address) is
      P     : Process_Control_Block
        with Import, Address => Proc_Addr;
      Found : Boolean := False;
      Iter  : Natural := 0;
      Ent   : Sig_Queue_Entry;
   begin
      if Proc_Addr = System.Null_Address
        or else P.Trap_Frame = System.Null_Address
      then
         return;
      end if;

      --  Bound work per trap return so cross-core senders cannot livelock DAIF=0xF
      loop
         exit when Iter >= Sig_Queue_Root_Cap;
         Iter := Iter + 1;

         Found := False;
         Lock_Sig_Q (P.Sig_Q_Lock'Address);
         if P.Sig_Q_Count > 0 then
            for Step in 0 .. Natural (P.Sig_Q_Count) - 1 loop
               declare
                  Idx : constant Natural :=
                    Natural ((P.Sig_Q_Head + Unsigned_32 (Step))
                             mod Unsigned_32 (Sig_Queue_Root_Cap));
                  S   : constant Unsigned_32 := P.Sig_Queue (Idx).Sig;
               begin
                  if S < Max_Signals
                    and then (S = Signals.SIGKILL
                              or else (P.Sig_Mask
                                       and Shift_Left (Unsigned_64 (1), Natural (S))) = 0)
                  then
                     Ent   := P.Sig_Queue (Idx);
                     Found := True;
                     for J in Step .. Natural (P.Sig_Q_Count) - 2 loop
                        declare
                           Dst_I : constant Natural :=
                             Natural ((P.Sig_Q_Head + Unsigned_32 (J))
                                      mod Unsigned_32 (Sig_Queue_Root_Cap));
                           Src_I : constant Natural :=
                             Natural ((P.Sig_Q_Head + Unsigned_32 (J + 1))
                                      mod Unsigned_32 (Sig_Queue_Root_Cap));
                        begin
                           P.Sig_Queue (Dst_I) := P.Sig_Queue (Src_I);
                        end;
                     end loop;
                     P.Sig_Q_Tail  := (P.Sig_Q_Tail + Unsigned_32 (Sig_Queue_Root_Cap) - 1)
                                      mod Unsigned_32 (Sig_Queue_Root_Cap);
                     P.Sig_Q_Count := P.Sig_Q_Count - 1;
                     exit;
                  end if;
               end;
            end loop;
         end if;
         Unlock_Sig_Q (P.Sig_Q_Lock'Address);

         exit when not Found;

         declare
            Handler : constant Unsigned_64 := P.Sig_Handlers (Natural (Ent.Sig));
         begin
            if Handler = 1 and then Signals.Is_Ignorable (Ent.Sig) then
               null; -- SIG_IGN
            elsif Handler = 0 or else not Signals.Is_Catchable (Ent.Sig) then
               case Signals.Default_For (Ent.Sig) is
                  when Signals.Act_Ignore =>
                     null;
                  when Signals.Act_Terminate =>
                     if P.PID = Init_PID then
                        Diagnostics.Panic
                          (Code => "INIT_SIGNAL",
                           Arg  => Unsigned_64 (Ent.Sig),
                           Note => "Attempted to kill init");
                     end if;
                     Sys_Exit_Impl
                       (Proc_Addr,
                        (if Ent.Sig = Signals.SIGKILL
                         then -1
                         else -Integer_64 (Ent.Sig)));
                  when Signals.Act_Stop =>
                     Lock_Sig_Q (P.Sig_Q_Lock'Address);
                     P.State := Proc_Blocked;
                     Unlock_Sig_Q (P.Sig_Q_Lock'Address);
                     SWKT.Block_Self;
                  when Signals.Act_Continue | Signals.Act_Report =>
                     Signals.Handle_Default (Proc_Addr, Ent.Sig, Ent.Value);
               end case;
            else
               declare
                  TF       : Trap_Frame_Record
                    with Import, Address => P.Trap_Frame;
                  Frame_VA : constant Unsigned_64 :=
                    (TF.SP_EL0 - Sig_Frame_Size) and not 16#F#;
               begin
                  if Frame_VA >= P.UStack_Base and then Frame_VA < P.UStack_Top then
                     declare
                        SF : Sig_Frame_Record
                          with Import,
                               Address => To_Address (Integer_Address (Frame_VA));
                     begin
                        Copy_Bytes
                          (Unsigned_64 (To_Integer (SF.Saved_TF'Address)),
                           Unsigned_64 (To_Integer (P.Trap_Frame)),
                           Trap_Frame_Size);
                        SF.Saved_Mask := P.Sig_Mask;
                        P.Sig_Mask    := P.Sig_Mask
                          or Shift_Left (Unsigned_64 (1), Natural (Ent.Sig));
                        TF.SP_EL0  := Frame_VA;
                        TF.X (0)   := Unsigned_64 (Ent.Sig);
                        TF.X (1)   := Ent.Value;
                        TF.ELR_EL1 := Handler;
                        return;
                     end;
                  end if;
               end;
            end if;
         end;
      end loop;
   end Check_Pending_Signals;

   procedure Set_Current (CPU_Idx : Natural; Proc : System.Address) is
   begin
      if CPU_Idx < Max_CPUs then
         Current_PCBs (CPU_Idx) := Proc;
      end if;
   end Set_Current;

   function Get_Current (CPU_Idx : Natural) return System.Address is
   begin
      if CPU_Idx < Max_CPUs then
         return Current_PCBs (CPU_Idx);
      end if;
      return System.Null_Address;
   end Get_Current;

end PCB;
