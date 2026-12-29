with Interfaces;
with System;
with System.Machine_Code;
with Per_CPU;
with SWKT_Mem;

package body SWKT_FP is
   use Interfaces;
   use System;
   use System.Machine_Code;

   FPEN_Mask : constant Unsigned_64 := Shift_Left (3, 20); -- CPACR_EL1[21:20]

   procedure Raw_FP_Save (Buf : Unsigned_64)
     with Import, Convention => C, External_Name => "swkt_fp_save";

   procedure Raw_FP_Restore (Buf : Unsigned_64)
     with Import, Convention => C, External_Name => "swkt_fp_restore";

   procedure Set_FPEN (Enabled : Boolean) is
      Val : Unsigned_64;
   begin
      Asm (Template => "mrs %0, cpacr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", Val),
           Volatile => True);

      if Enabled then
         Val := Val or FPEN_Mask;
      else
         Val := Val and not FPEN_Mask;
      end if;

      Asm (Template =>
             "msr cpacr_el1, %0" & ASCII.LF &
             "isb",
           Inputs   => Unsigned_64'Asm_Input ("r", Val),
           Clobber  => "memory",
           Volatile => True);
   end Set_FPEN;

   procedure Init_CPU is
   begin
      Set_FPEN (Enabled => False);
   end Init_CPU;

   procedure On_Switch_In (C : in out Per_CPU_Data; Next : Task_Handle) is
   begin
      Set_FPEN (Enabled => C.Active_FP_Task /= Null_Task and then C.Active_FP_Task = Next);
   end On_Switch_In;

   procedure Flush_If_Active (C : in out Per_CPU_Data; Task_Ptr : Task_Handle) is
   begin
      if C.Active_FP_Task /= Task_Ptr or else Task_Ptr = Null_Task then
         return;
      end if;

      declare
         T : TCB
           with Import, Address => Task_Ptr;
      begin
         if T.FP_State /= 0 then
            Set_FPEN (Enabled => True);
            Raw_FP_Save (T.FP_State);
         end if;
      end;

      Set_FPEN (Enabled => False);
      C.Active_FP_Task := Null_Task;
   end Flush_If_Active;

   procedure Discard_If_Active (C : in out Per_CPU_Data; Task_Ptr : Task_Handle) is
   begin
      if C.Active_FP_Task = Task_Ptr then
         Set_FPEN (Enabled => False);
         C.Active_FP_Task := Null_Task;
      end if;
   end Discard_If_Active;

   function Handle_Trap return Boolean is
      C    : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Prev : constant Task_Handle := C.Active_FP_Task;
      Cur  : constant Task_Handle := C.Current;
      Buf  : Unsigned_64;
   begin
      if C.In_IRQ /= 0 or else C.In_Feather /= 0 or else Cur = Null_Task then
         return False;
      end if;

      declare
         Cur_T : TCB
           with Import, Address => Cur;
      begin
         if Cur = C.Idle_Task then
            return False;
         end if;

         Set_FPEN (Enabled => True);

         if Prev /= Null_Task and then Prev /= Cur then
            declare
               Prev_T : TCB
                 with Import, Address => Prev;
            begin
               if Prev_T.FP_State /= 0 then
                  Raw_FP_Save (Prev_T.FP_State);
               end if;
            end;
         end if;

         if Cur_T.FP_State = 0 then
            Buf := SWKT_Mem.Alloc_FP_State (C.FP_Free_List);
            if Buf = 0 then
               Set_FPEN (Enabled => False);
               return False;
            end if;
            Cur_T.FP_State := Buf;
            Cur_T.Has_FP   := True;
         end if;

         if Prev /= Cur then
            Raw_FP_Restore (Cur_T.FP_State);
         end if;
      end;

      C.Active_FP_Task := Cur;
      return True;
   end Handle_Trap;
end SWKT_FP;
