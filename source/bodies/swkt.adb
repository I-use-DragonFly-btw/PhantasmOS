with System.Machine_Code;
with System.Storage_Elements;
with SWKT_Atomics;
with CPU_Topology;
with Idle_Map;
with MPSC_Inbox;
with Per_CPU;
with SWKT_Mem;
with SWKT_FP;
with Heap;

package body SWKT is
   use System.Machine_Code;
   use System.Storage_Elements;
   use SWKT_Atomics;
   use type System.Address;
   
   procedure PCB_On_Task_Switch
     (CPU_Idx : Unsigned_32;
      Task_H  : Task_Handle)
     with Import, Convention => C, External_Name => "pcb_on_task_switch";
   
   procedure Context_Switch
     (Old_SP_Slot : System.Address;
      New_SP      : Unsigned_64)
     with Import, Convention => C, External_Name => "swkt_context_switch";

   procedure Run_On_Stack
     (Stack_Top : Unsigned_64;
      Fn_Addr   : Unsigned_64;
      Arg       : Unsigned_64)
     with Import, Convention => C, External_Name => "swkt_run_on_stack";

   Task_Trampoline_Sym : Character
     with Import, Convention => C, External_Name => "swkt_task_trampoline";
     
     
     type Prealloc_Entry is record
      Idle_Handle  : Task_Handle;
      Feather_Base : Unsigned_64;
   end record
     with Alignment => 8;

   Prealloc_Stride : constant := 16;

   pragma Compile_Time_Error
     (Prealloc_Entry'Size > Prealloc_Stride * 8,
      "Prealloc_Entry exceeds 16 bytes");

   Prealloc_Base  : System.Address;
   Prealloc_Count : Natural;

   function Prealloc_Addr (Idx : Natural) return System.Address is
   begin
      return Prealloc_Base
        + Storage_Offset (Unsigned_64 (Idx) * Unsigned_64 (Prealloc_Stride));
   end Prealloc_Addr;

   function Priority_For (Tier : Weight_Tier) return Priority_Band is
   begin
      case Tier is
         when Tier_Feather => return Prio_Interrupt;
         when Tier_Light   => return Prio_Light;
         when Tier_Elastic => return Prio_Elastic;
         when Tier_Heavy   => return Prio_User;
      end case;
   end Priority_For;

   function Quantum_For (Tier : Weight_Tier) return Unsigned_32 is
   begin
      case Tier is
         when Tier_Feather => return 0;
         when Tier_Light   => return Light_Budget_Ticks;
         when Tier_Elastic => return Elastic_Quantum_Ticks;
         when Tier_Heavy   => return User_Quantum_Ticks;
      end case;
   end Quantum_For;

   procedure Queue_Push_Tail (Q : in out Run_Queue; Handle : Task_Handle) is
      T : TCB
        with Import, Address => Handle;
   begin
      T.Next := Null_Task;
      T.Prev := Q.Tail;
      if Q.Tail /= Null_Task then
         declare
            Tail_T : TCB
              with Import, Address => Q.Tail;
         begin
            Tail_T.Next := Handle;
         end;
      else
         Q.Head := Handle;
      end if;
      Q.Tail := Handle;
   end Queue_Push_Tail;

   procedure Queue_Push_Head (Q : in out Run_Queue; Handle : Task_Handle) is
      T : TCB
        with Import, Address => Handle;
   begin
      T.Prev := Null_Task;
      T.Next := Q.Head;
      if Q.Head /= Null_Task then
         declare
            Head_T : TCB
              with Import, Address => Q.Head;
         begin
            Head_T.Prev := Handle;
         end;
      else
         Q.Tail := Handle;
      end if;
      Q.Head := Handle;
   end Queue_Push_Head;

   function Queue_Pop_Head (Q : in out Run_Queue) return Task_Handle is
      Head : constant Task_Handle := Q.Head;
      Next : Task_Handle;
   begin
      if Head = Null_Task then
         return Null_Task;
      end if;

      declare
         T : TCB
           with Import, Address => Head;
      begin
         Next   := T.Next;
         T.Prev := Null_Task;
         T.Next := Null_Task;
      end;

      Q.Head := Next;
      if Next /= Null_Task then
         declare
            Next_T : TCB
              with Import, Address => Next;
         begin
            Next_T.Prev := Null_Task;
         end;
      else
         Q.Tail := Null_Task;
      end if;

      return Head;
   end Queue_Pop_Head;
   

   procedure Enqueue_Ready
     (C       : in out Per_CPU_Data;
      Handle  : Task_Handle;
      At_Head : Boolean)
   is
      T : TCB
        with Import, Address => Handle;
   begin
      if Handle = C.Idle_Task or else T.State = State_Ready then
         return;
      end if;

      T.State := State_Ready;
      if At_Head then
         Queue_Push_Head (C.Queues (T.Priority), Handle);
      else
         Queue_Push_Tail (C.Queues (T.Priority), Handle);
      end if;
   end Enqueue_Ready;

   function Highest_Ready (C : Per_CPU_Data) return Task_Handle is
   begin
      for P in reverse Priority_Band loop
         if C.Queues (P).Head /= Null_Task then
            return C.Queues (P).Head;
         end if;
      end loop;
      return Null_Task;
   end Highest_Ready;

   function Has_Any_Ready (C : Per_CPU_Data) return Boolean is
   begin
      return Highest_Ready (C) /= Null_Task;
   end Has_Any_Ready;

   function Push_Feather_Local
     (C       : in out Per_CPU_Data;
      Fn_Addr : Unsigned_64;
      Arg     : Unsigned_64) return Boolean
   is
      H   : constant Unsigned_32 := C.Feather_Head;
      Idx : Natural;
   begin
      if (H - C.Feather_Tail) >= Unsigned_32 (Feather_Capacity) then
         C.Dropped_Feathers := C.Dropped_Feathers + 1;
         return False;
      end if;

      Idx                := Natural (H and Feather_Mask);
      C.Feathers (Idx)   := (Fn => Fn_Addr, Arg => Arg);
      C.Feather_Head     := H + 1;
      C.Pending_Flags    := C.Pending_Flags or Flag_Feather;
      return True;
   end Push_Feather_Local;

   procedure Drain_Feather (C : in out Per_CPU_Data) is
      Idx : Natural;
      Ent : Feather_Entry;
   begin
      if C.In_Feather /= 0 or else C.Feather_Stack_Top = 0 then
         return;
      end if;

      C.In_Feather := 1;
      while C.Feather_Tail /= C.Feather_Head loop
         Idx            := Natural (C.Feather_Tail and Feather_Mask);
         Ent            := C.Feathers (Idx);
         C.Feather_Tail := C.Feather_Tail + 1;
         if Ent.Fn /= 0 then
            Run_On_Stack (C.Feather_Stack_Top, Ent.Fn, Ent.Arg);
         end if;
      end loop;
      C.In_Feather := 0;
   end Drain_Feather;

   procedure Reclaim_Task (C : in out Per_CPU_Data; Handle : Task_Handle) is
      T    : TCB
        with Import, Address => Handle;
      Home : CPU_ID;
      Msg  : IPI_Message;
   begin
      if T.Owns_Stack and then T.Stack_Base /= 0 then
         SWKT_Mem.Free_Stack (T.Stack_Base, T.Stack_Size);
         T.Owns_Stack := False;
         T.Stack_Base := 0;
         T.Stack_Size := 0;
      end if;

      Home := CPU_ID (T.Home_CPU);
      if Home = C.Self_ID then
         if T.FP_State /= 0 then
            SWKT_Mem.Free_FP_State (C.FP_Free_List, T.FP_State);
            T.FP_State := 0;
         end if;
         SWKT_Mem.Free_TCB (C.TCB_Free_List, Handle);
      else
         Msg :=
           (Op => IPI_Reclaim, Pad => 0, Target => Handle, Arg1 => 0, Arg2 => 0);
         if MPSC_Inbox.Push (Home, Msg) then
            Per_CPU.Send_IPI (Home);
         end if;
      end if;
   end Reclaim_Task;

   --  Runs on the INCOMING task's stack with PSTATE.I = 1
   procedure Post_Switch is
      C    : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Reap : constant Task_Handle := C.Pending_Reap;
      Mig  : constant Task_Handle := C.Pending_Migrate;
      Tgt  : constant CPU_ID      := C.Pending_Migrate_Target;
      Msg  : IPI_Message;
   begin
      SWKT_FP.On_Switch_In (C, C.Current);
      PCB_On_Task_Switch (Unsigned_32 (C.Self_ID), C.Current);
      
      

      if Reap /= Null_Task then
         C.Pending_Reap := Null_Task;
         Reclaim_Task (C, Reap);
      end if;

      if Mig /= Null_Task then
         C.Pending_Migrate := Null_Task;
         declare
            M : TCB
              with Import, Address => Mig;
         begin
            Store_Release_U32 (M.Owner_CPU'Address, Unsigned_32 (Tgt));
         end;

         Msg :=
           (Op => IPI_Migrate_In, Pad => 0, Target => Mig, Arg1 => 0, Arg2 => 0);
         if MPSC_Inbox.Push (Tgt, Msg) then
            Per_CPU.Send_IPI (Tgt);
         else
            declare
               M : TCB
                 with Import, Address => Mig;
            begin
               Store_Release_U32 (M.Owner_CPU'Address, Unsigned_32 (C.Self_ID));
            end;
            Enqueue_Ready (C, Mig, At_Head => True);
            C.Active_Count := C.Active_Count + 1;
         end if;
      end if;
   end Post_Switch;

   procedure Post_Switch_New_Task
     with Export, Convention => C, External_Name => "swkt_post_switch_new_task";

   procedure Post_Switch_New_Task is
   begin
      Post_Switch;
   end Post_Switch_New_Task;

   procedure Handle_IPI_Message (C : in out Per_CPU_Data; Msg : IPI_Message) is
      Owner  : CPU_ID;
      Unused : Boolean;
      pragma Unreferenced (Unused);
   begin
      case Msg.Op is
         when IPI_Nop =>
            null;

         when IPI_Run_Feather =>
            Unused := Push_Feather_Local (C, Msg.Arg1, Msg.Arg2);

         when IPI_Wakeup =>
            if Msg.Target = Null_Task then
               return;
            end if;
            declare
               T     : TCB
                 with Import, Address => Msg.Target;
               Cur_T : TCB
                 with Import, Address => C.Current;
            begin
               Owner := CPU_ID (Load_Acquire_U32 (T.Owner_CPU'Address));
               if Owner /= C.Self_ID then
                  if MPSC_Inbox.Push (Owner, Msg) then
                     Per_CPU.Send_IPI (Owner);
                  end if;
               elsif T.State = State_Blocked then
                  Enqueue_Ready (C, Msg.Target, At_Head => False);
                  if C.Current = C.Idle_Task or else T.Priority > Cur_T.Priority then
                     C.Pending_Flags := C.Pending_Flags or Flag_Resched;
                  end if;
               elsif T.State = State_Migrating then
                  T.Wake_Pending := 1;
               end if;
            end;

         when IPI_Migrate_In =>
            if Msg.Target = Null_Task then
               return;
            end if;
            declare
               T     : TCB
                 with Import, Address => Msg.Target;
               Cur_T : TCB
                 with Import, Address => C.Current;
            begin
               if T.State = State_Migrating then
                  T.Wake_Pending := 0;
                  Enqueue_Ready (C, Msg.Target, At_Head => False);
                  C.Active_Count := C.Active_Count + 1;
                  if C.Current = C.Idle_Task or else T.Priority > Cur_T.Priority then
                     C.Pending_Flags := C.Pending_Flags or Flag_Resched;
                  end if;
               end if;
            end;

         when IPI_Reclaim =>
            if Msg.Target = Null_Task then
               return;
            end if;
            declare
               T : TCB
                 with Import, Address => Msg.Target;
            begin
               if CPU_ID (T.Home_CPU) = C.Self_ID then
                  if T.FP_State /= 0 then
                     SWKT_Mem.Free_FP_State (C.FP_Free_List, T.FP_State);
                     T.FP_State := 0;
                  end if;
                  SWKT_Mem.Free_TCB (C.TCB_Free_List, Msg.Target);
               end if;
            end;

         when others =>
            null;
      end case;
   end Handle_IPI_Message;

   procedure Drain_IPIQ (C : in out Per_CPU_Data) is
      Msg : IPI_Message;
   begin
      while MPSC_Inbox.Pop (C.Self_ID, Msg) loop
         Handle_IPI_Message (C, Msg);
      end loop;
   end Drain_IPIQ;

   --  Push a queued Elastic task to an idle CPU if available (zero stealing)
   procedure Try_Push_Elastic (C : in out Per_CPU_Data) is
      Dst    : CPU_ID;
      Handle : Task_Handle;
      Msg    : IPI_Message;
   begin
      if CPU_Topology.CPU_Count <= 1
        or else C.Current = C.Idle_Task
        or else C.Queues (Prio_Elastic).Head = Null_Task
      then
         return;
      end if;

      if not Idle_Map.Try_Claim_Idle (Exclude => C.Self_ID, Target => Dst) then
         return;
      end if;

      if not MPSC_Inbox.Has_Space (Dst) then
         return;
      end if;

      Handle := Queue_Pop_Head (C.Queues (Prio_Elastic));
      if Handle = Null_Task then
         Idle_Map.Set_Idle (Dst);
         return;
      end if;

      SWKT_FP.Flush_If_Active (C, Handle);

      declare
         T : TCB
           with Import, Address => Handle;
      begin
         T.State := State_Migrating;
         Store_Release_U32 (T.Owner_CPU'Address, Unsigned_32 (Dst));
      end;

      Msg :=
        (Op => IPI_Migrate_In, Pad => 0, Target => Handle, Arg1 => 0, Arg2 => 0);
      if MPSC_Inbox.Push (Dst, Msg) then
         if C.Active_Count > 0 then
            C.Active_Count := C.Active_Count - 1;
         end if;
         Per_CPU.Send_IPI (Dst);
      else
         declare
            T : TCB
              with Import, Address => Handle;
         begin
            Store_Release_U32 (T.Owner_CPU'Address, Unsigned_32 (C.Self_ID));
         end;
         Enqueue_Ready (C, Handle, At_Head => True);
      end if;
   end Try_Push_Elastic;

   --  Requires PSTATE.I = 1
   
      function Best_SP (Handle : Task_Handle) return Unsigned_64 is
      T : TCB
        with Import, Address => Handle;
   begin
      return T.Saved_SP;
   end Best_SP;
   
   procedure Schedule_Locked
     (C               : in out Per_CPU_Data;
      Allow_Same_Prio : Boolean;
      Quantum_Expired : Boolean)
   is
      Cur         : constant Task_Handle := C.Current;
      Cur_T       : TCB
        with Import, Address => Cur;
      Best        : Task_Handle;
      Should_Swap : Boolean := False;
      Rotate      : Boolean := False;
   begin
      if Cur_T.State = State_Running then
         Best := Highest_Ready (C);
         if Best /= Null_Task then
            declare
               Best_T : TCB
                 with Import, Address => Best;
            begin
               if Cur = C.Idle_Task or else Best_T.Priority > Cur_T.Priority then
                  Should_Swap := True;
               elsif Best_T.Priority = Cur_T.Priority then
                  if Allow_Same_Prio
                    or else (Quantum_Expired
                             and then (Cur_T.Priority = Prio_Elastic
                                       or else Cur_T.Priority = Prio_User))
                  then
                     Should_Swap := True;
                     Rotate      := True;
                  end if;
               end if;
            end;
         end if;

         if not Should_Swap then
            return;
         end if;

         declare
            Best_T : TCB
              with Import, Address => Best;
         begin
            Best := Queue_Pop_Head (C.Queues (Best_T.Priority));
         end;

         if Cur /= C.Idle_Task then
            Enqueue_Ready (C, Cur, At_Head => not Rotate);
         end if;
      else
         Best := Highest_Ready (C);
         if Best = Null_Task then
            Best := C.Idle_Task;
         else
            declare
               Best_T : TCB
                 with Import, Address => Best;
            begin
               Best := Queue_Pop_Head (C.Queues (Best_T.Priority));
            end;
         end if;
      end if;

      if Best = Cur then
         Cur_T.State := State_Running;
         return;
      end if;

      declare
         Best_T : TCB
           with Import, Address => Best;
      begin
         Best_T.State := State_Running;
      end;

      C.Current := Best;
      Compiler_Barrier;
      Context_Switch (Cur_T.Saved_SP'Address, Best_SP (Best));
      Post_Switch;
   end Schedule_Locked;



   --  Requires PSTATE.I = 1, C.In_IRQ = 0, C.In_Feather = 0, Cur.Crit_Count = 0
   procedure Drain_Pending is
      Flags : Unsigned_32;
   begin
      loop
         declare
            C     : Per_CPU_Data
              with Import, Address => Per_CPU.Current_CPU_Addr;
            Cur_T : TCB
              with Import, Address => C.Current;
         begin
            exit when C.In_IRQ /= 0
              or else C.In_Feather /= 0
              or else Cur_T.Crit_Count /= 0;

            Flags := C.Pending_Flags;
            exit when Flags = Flag_None;
            C.Pending_Flags := Flag_None;

            if (Flags and Flag_IPI) /= 0 then
               Drain_IPIQ (C);
            end if;

            if (Flags and Flag_Feather) /= 0 or else C.Feather_Head /= C.Feather_Tail then
               Drain_Feather (C);
            end if;

            if (Flags and Flag_Balance) /= 0 then
               Try_Push_Elastic (C);
            end if;

            if (Flags and (Flag_Resched or Flag_Quantum or Flag_IPI)) /= 0 then
               Schedule_Locked
                 (C,
                  Allow_Same_Prio => False,
                  Quantum_Expired => (Flags and Flag_Quantum) /= 0);
            end if;
         end;
      end loop;
   end Drain_Pending;

   function Init_CPU
     (ID                : CPU_ID;
      Boot_Stack_Bottom : System.Address;
      Boot_Stack_Top    : System.Address) return Boolean
   is
      Idx     : constant Natural     := Natural (ID);
      Idle    : Task_Handle;
      F_Stack : Unsigned_64;
      Base    : constant Unsigned_64 := Unsigned_64 (To_Integer (Boot_Stack_Bottom));
      Top     : constant Unsigned_64 := Unsigned_64 (To_Integer (Boot_Stack_Top));
   begin
      if Prealloc_Base = System.Null_Address or else Idx >= Prealloc_Count then
         return False;
      end if;

      declare
         Slot : Prealloc_Entry
           with Import, Address => Prealloc_Addr (Idx);
      begin
         F_Stack := Slot.Feather_Base;
         Idle    := Slot.Idle_Handle;
         if F_Stack = 0 or else Idle = Null_Task then
            return False;
         end if;

         Slot.Feather_Base := 0;
         Slot.Idle_Handle  := Null_Task;
      end;

      declare
         Idle_T : TCB
           with Import, Address => Idle;
      begin
         Idle_T.Saved_SP   := Top;
         Idle_T.Stack_Base := Base;
         Idle_T.Stack_Size := Top - Base;
         Idle_T.Owner_CPU  := Unsigned_32 (ID);
         Idle_T.Home_CPU   := Unsigned_32 (ID);
         Idle_T.Tier       := Tier_Light;
         Idle_T.Priority   := Prio_Idle;
         Idle_T.State      := State_Running;
         Idle_T.Owns_Stack := False;
      end;

      Per_CPU.Bind_CPU (ID, Idle, F_Stack);
      SWKT_FP.Init_CPU;
      return True;
   end Init_CPU;

   function Init_Boot_System
     (DTB_Addr          : System.Address;
      DTB_Size          : Unsigned_64;
      Boot_Stack_Bottom : System.Address;
      Boot_Stack_Top    : System.Address) return Boolean
   is
      Count       : Positive;
      Table_Bytes : Unsigned_64;
   begin
      if not CPU_Topology.Is_Initialized then
         CPU_Topology.Init_From_DTB (DTB_Addr, DTB_Size);
      end if;

      Count := CPU_Topology.CPU_Count;
      Idle_Map.Init (Count);
      MPSC_Inbox.Init (Count);

      if not Per_CPU.Init_Pool (Count) then
         return False;
      end if;

      Table_Bytes :=
        (Unsigned_64 (Count) * Unsigned_64 (Prealloc_Stride)
         + Heap.Page_Size - 1)
        and not (Heap.Page_Size - 1);

      Prealloc_Count := 0;
      Prealloc_Base  := Heap.Alloc (Heap.Low_Heap, Table_Bytes);
      if Prealloc_Base = System.Null_Address then
         return False;
      end if;

      for I in 0 .. Count - 1 loop
         declare
            Slot : Prealloc_Entry
              with Import, Address => Prealloc_Addr (I);
         begin
            Slot.Idle_Handle  := Null_Task;
            Slot.Feather_Base := 0;
         end;
      end loop;

      for I in 0 .. Count - 1 loop
         declare
            ID      : constant CPU_ID := CPU_ID (I);
            C       : Per_CPU_Data
              with Import, Address => Per_CPU.Slot_Addr (ID);
            F_Stack : Unsigned_64;
            Idle    : Task_Handle;
            Slot    : Prealloc_Entry
              with Import, Address => Prealloc_Addr (I);
         begin
            F_Stack := SWKT_Mem.Alloc_Stack (Feather_Stack_Size);
            if F_Stack = 0 then
               return False;
            end if;

            Idle := SWKT_Mem.Alloc_TCB (ID, C.TCB_Free_List);
            if Idle = Null_Task then
               SWKT_Mem.Free_Stack (F_Stack, Feather_Stack_Size);
               return False;
            end if;

            Slot.Idle_Handle  := Idle;
            Slot.Feather_Base := F_Stack;
         end;
      end loop;

      Prealloc_Count := Count;
      DSB_ISHST;
      return Init_CPU (0, Boot_Stack_Bottom, Boot_Stack_Top);
   end Init_Boot_System;

   procedure Crit_Enter is
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur_T : TCB
        with Import, Address => C.Current;
   begin
      Cur_T.Crit_Count := Cur_T.Crit_Count + 1;
      Compiler_Barrier;
   end Crit_Enter;

   procedure Crit_Exit is
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur_T : TCB
        with Import, Address => C.Current;
      Saved : Unsigned_64;
   begin
      Compiler_Barrier;
      if Cur_T.Crit_Count = 0 then
         return;
      end if;

      Cur_T.Crit_Count := Cur_T.Crit_Count - 1;
      Compiler_Barrier;

      if Cur_T.Crit_Count /= 0 or else C.Pending_Flags = Flag_None then
         return;
      end if;

      Saved := Save_And_Mask_IRQ;
      Drain_Pending;
      Restore_DAIF (Saved);
   end Crit_Exit;

   function Post_Feather_Local
     (Fn_Addr : System.Address;
      Arg     : Unsigned_64) return Boolean
   is
      Saved : Unsigned_64;
      Ok    : Boolean;
   begin
      if To_Integer (Fn_Addr) = 0 then
         return False;
      end if;

      Saved := Save_And_Mask_IRQ;
      declare
         C     : Per_CPU_Data
           with Import, Address => Per_CPU.Current_CPU_Addr;
         Cur_T : TCB
           with Import, Address => C.Current;
      begin
         Ok := Push_Feather_Local (C, Unsigned_64 (To_Integer (Fn_Addr)), Arg);
         if Ok
           and then C.In_IRQ = 0
           and then C.In_Feather = 0
           and then Cur_T.Crit_Count = 0
         then
            Drain_Pending;
         end if;
      end;
      Restore_DAIF (Saved);
      return Ok;
   end Post_Feather_Local;

   function Post_Feather_On
     (Target  : CPU_ID;
      Fn_Addr : System.Address;
      Arg     : Unsigned_64) return Boolean
   is
      Msg : IPI_Message;
   begin
      if To_Integer (Fn_Addr) = 0 or else Target >= CPU_Topology.CPU_Count then
         return False;
      end if;

      if Target = Per_CPU.My_CPU_ID then
         return Post_Feather_Local (Fn_Addr, Arg);
      end if;

      Msg :=
        (Op     => IPI_Run_Feather,
         Pad    => 0,
         Target => Null_Task,
         Arg1   => Unsigned_64 (To_Integer (Fn_Addr)),
         Arg2   => Arg);

      if not MPSC_Inbox.Push (Target, Msg) then
         return False;
      end if;
      Per_CPU.Send_IPI (Target);
      return True;
   end Post_Feather_On;

   function Spawn
     (Entry_Addr : System.Address;
      Arg        : Unsigned_64;
      Tier       : Weight_Tier := Tier_Light;
      Stack_Size : Unsigned_64 := 0;
      User_TTBR0 : Unsigned_64 := 0;
      ASID       : Unsigned_16 := 0) return Task_Handle
   is
      Actual_Size : Unsigned_64;
      Saved       : Unsigned_64;
      Handle      : Task_Handle;
      Stack_Base  : Unsigned_64;
      Stack_Top   : Unsigned_64;
      Frame_Addr  : Unsigned_64;
      Prio        : Priority_Band;
      Dst         : CPU_ID;
      Push_Msg    : IPI_Message;
   begin
      if Tier = Tier_Feather or else To_Integer (Entry_Addr) = 0 then
         return Null_Task;
      end if;

      Actual_Size :=
        (if Stack_Size = 0 then SWKT_Mem.Default_Stack_For (Tier) else Stack_Size);
      if Actual_Size < 16#1000# or else (Actual_Size and 15) /= 0 then
         return Null_Task;
      end if;

      Prio  := Priority_For (Tier);
      Saved := Save_And_Mask_IRQ;
      declare
         C     : Per_CPU_Data
           with Import, Address => Per_CPU.Current_CPU_Addr;
         Cur_T : TCB
           with Import, Address => C.Current;
      begin
         Handle := SWKT_Mem.Alloc_TCB (C.Self_ID, C.TCB_Free_List);
         if Handle = Null_Task then
            Restore_DAIF (Saved);
            return Null_Task;
         end if;

         Stack_Base := SWKT_Mem.Alloc_Stack (Actual_Size);
         if Stack_Base = 0 then
            SWKT_Mem.Free_TCB (C.TCB_Free_List, Handle);
            Restore_DAIF (Saved);
            return Null_Task;
         end if;

         Stack_Top  := (Stack_Base + Actual_Size) and not 16#F#;
         Frame_Addr := Stack_Top - 96;

         declare
            type Switch_Frame is array (0 .. 11) of Unsigned_64;
            Frame : Switch_Frame
              with Import, Address => To_Address (Integer_Address (Frame_Addr));
         begin
            Frame (0) := Unsigned_64 (To_Integer (Entry_Addr));
            Frame (1) := Arg;
            for K in 2 .. 10 loop
               Frame (K) := 0;
            end loop;
            Frame (11) := Unsigned_64 (To_Integer (Task_Trampoline_Sym'Address));
         end;

         declare
            T : TCB
              with Import, Address => Handle;
         begin
            T.Saved_SP   := Frame_Addr;
            T.Stack_Base := Stack_Base;
            T.Stack_Size := Actual_Size;
            T.User_TTBR0 := User_TTBR0;
            T.ASID       := ASID;
            T.Ticks_Left := Quantum_For (Tier);
            T.Owner_CPU  := Unsigned_32 (C.Self_ID);
            T.Home_CPU   := Unsigned_32 (C.Self_ID);
            T.Tier       := Tier;
            T.Priority   := Prio;
            T.State      := State_Blocked;
            T.Owns_Stack := True;
         end;

         --  Push new Elastic/Heavy work directly to an idle core if one is free
         if (Tier = Tier_Elastic or else Tier = Tier_Heavy)
           and then CPU_Topology.CPU_Count > 1
           and then C.Current /= C.Idle_Task
           and then Idle_Map.Try_Claim_Idle (Exclude => C.Self_ID, Target => Dst)
         then
            declare
               T : TCB
                 with Import, Address => Handle;
            begin
               T.State := State_Migrating;
               Store_Release_U32 (T.Owner_CPU'Address, Unsigned_32 (Dst));
            end;

            Push_Msg :=
              (Op => IPI_Migrate_In, Pad => 0, Target => Handle, Arg1 => 0, Arg2 => 0);
            if MPSC_Inbox.Push (Dst, Push_Msg) then
               Per_CPU.Send_IPI (Dst);
               Restore_DAIF (Saved);
               return Handle;
            end if;

            declare
               T : TCB
                 with Import, Address => Handle;
            begin
               Store_Release_U32 (T.Owner_CPU'Address, Unsigned_32 (C.Self_ID));
            end;
         end if;

         Enqueue_Ready (C, Handle, At_Head => False);
         C.Active_Count := C.Active_Count + 1;

         if C.Current = C.Idle_Task or else Prio > Cur_T.Priority then
            if Cur_T.Crit_Count = 0 and then C.In_IRQ = 0 and then C.In_Feather = 0 then
               Schedule_Locked (C, Allow_Same_Prio => False, Quantum_Expired => False);
            else
               C.Pending_Flags := C.Pending_Flags or Flag_Resched;
            end if;
         end if;
      end;

      Restore_DAIF (Saved);
      return Handle;
   end Spawn;

   procedure Yield is
      Saved : constant Unsigned_64 := Save_And_Mask_IRQ;
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur_T : TCB
        with Import, Address => C.Current;
   begin
      if Cur_T.Tier = Tier_Light then
         Cur_T.Ticks_Left := Light_Budget_Ticks;
      end if;

      if Cur_T.Crit_Count = 0 and then C.In_IRQ = 0 and then C.In_Feather = 0 then
         Schedule_Locked (C, Allow_Same_Prio => True, Quantum_Expired => False);
      else
         C.Pending_Flags := C.Pending_Flags or Flag_Resched;
      end if;
      Restore_DAIF (Saved);
   end Yield;

   procedure Block_Self is
      Saved : constant Unsigned_64 := Save_And_Mask_IRQ;
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur_T : TCB
        with Import, Address => C.Current;
   begin
      if C.Current /= C.Idle_Task and then C.In_Feather = 0 then
         if Cur_T.Tier = Tier_Light then
            Cur_T.Ticks_Left := Light_Budget_Ticks;
         end if;
         Cur_T.State := State_Blocked;
         Schedule_Locked (C, Allow_Same_Prio => False, Quantum_Expired => False);
      end if;
      Restore_DAIF (Saved);
   end Block_Self;

   function Wakeup (Target : Task_Handle) return Boolean is
      Saved : Unsigned_64;
      Owner : CPU_ID;
      Self  : CPU_ID;
      Msg   : IPI_Message;
      Dst   : CPU_ID;
   begin
      if Target = Null_Task then
         return False;
      end if;

      Self := Per_CPU.My_CPU_ID;
      declare
         T : TCB
           with Import, Address => Target;
      begin
         Owner := CPU_ID (Load_Acquire_U32 (T.Owner_CPU'Address));
      end;

      if Owner /= Self then
         Msg :=
           (Op => IPI_Wakeup, Pad => 0, Target => Target, Arg1 => 0, Arg2 => 0);
         if not MPSC_Inbox.Push (Owner, Msg) then
            return False;
         end if;
         Per_CPU.Send_IPI (Owner);
         return True;
      end if;

      Saved := Save_And_Mask_IRQ;
      declare
         C     : Per_CPU_Data
           with Import, Address => Per_CPU.Current_CPU_Addr;
         T     : TCB
           with Import, Address => Target;
         Cur_T : TCB
           with Import, Address => C.Current;
      begin
         if T.State = State_Blocked then
            if T.Tier = Tier_Elastic
              and then CPU_Topology.CPU_Count > 1
              and then C.Current /= C.Idle_Task
              and then Idle_Map.Try_Claim_Idle (Exclude => C.Self_ID, Target => Dst)
            then
               SWKT_FP.Flush_If_Active (C, Target);
               T.State := State_Migrating;
               Store_Release_U32 (T.Owner_CPU'Address, Unsigned_32 (Dst));
               Msg :=
                 (Op => IPI_Migrate_In, Pad => 0, Target => Target, Arg1 => 0, Arg2 => 0);
               if MPSC_Inbox.Push (Dst, Msg) then
                  if C.Active_Count > 0 then
                     C.Active_Count := C.Active_Count - 1;
                  end if;
                  Per_CPU.Send_IPI (Dst);
                  Restore_DAIF (Saved);
                  return True;
               end if;
               Store_Release_U32 (T.Owner_CPU'Address, Unsigned_32 (C.Self_ID));
            end if;

            Enqueue_Ready (C, Target, At_Head => False);
            if C.Current = C.Idle_Task or else T.Priority > Cur_T.Priority then
               if Cur_T.Crit_Count = 0 and then C.In_IRQ = 0 and then C.In_Feather = 0 then
                  Schedule_Locked (C, Allow_Same_Prio => False, Quantum_Expired => False);
               else
                  C.Pending_Flags := C.Pending_Flags or Flag_Resched;
               end if;
            end if;
         end if;
      end;

      Restore_DAIF (Saved);
      return True;
   end Wakeup;

   function Migrate_Self (Target : CPU_ID) return Boolean is
      Saved : constant Unsigned_64 := Save_And_Mask_IRQ;
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur   : constant Task_Handle := C.Current;
      Cur_T : TCB
        with Import, Address => Cur;
   begin
      if Target >= CPU_Topology.CPU_Count then
         Restore_DAIF (Saved);
         return False;
      end if;

      if Target = C.Self_ID then
         Restore_DAIF (Saved);
         return True;
      end if;

      if Cur = C.Idle_Task
        or else Cur_T.Crit_Count /= 0
        or else C.In_IRQ /= 0
        or else C.In_Feather /= 0
        or else not MPSC_Inbox.Has_Space (Target)
      then
         Restore_DAIF (Saved);
         return False;
      end if;

      SWKT_FP.Flush_If_Active (C, Cur);
      Cur_T.State              := State_Migrating;
      C.Pending_Migrate        := Cur;
      C.Pending_Migrate_Target := Target;
      if C.Active_Count > 0 then
         C.Active_Count := C.Active_Count - 1;
      end if;

      Schedule_Locked (C, Allow_Same_Prio => False, Quantum_Expired => False);
      Restore_DAIF (Saved);
      return True;
   end Migrate_Self;

   procedure Exit_Current is
      Saved : constant Unsigned_64 := Save_And_Mask_IRQ;
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur   : constant Task_Handle := C.Current;
      Cur_T : TCB
        with Import, Address => Cur;
   begin
      if Cur = C.Idle_Task then
         Restore_DAIF (Saved);
         return;
      end if;

      SWKT_FP.Discard_If_Active (C, Cur);
      Cur_T.State    := State_Zombie;
      C.Pending_Reap := Cur;
      if C.Active_Count > 0 then
         C.Active_Count := C.Active_Count - 1;
      end if;

      Schedule_Locked (C, Allow_Same_Prio => False, Quantum_Expired => False);
      Restore_DAIF (Saved);
   end Exit_Current;

   procedure Idle_Once is
      Saved : constant Unsigned_64 := Save_And_Mask_IRQ;
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
   begin
      if C.Pending_Flags /= Flag_None or else C.Feather_Head /= C.Feather_Tail then
         Drain_Pending;
         Restore_DAIF (Saved);
         return;
      end if;

      if Has_Any_Ready (C) then
         Schedule_Locked (C, Allow_Same_Prio => False, Quantum_Expired => False);
         Restore_DAIF (Saved);
         return;
      end if;

      if CPU_Topology.CPU_Count > 1 then
         Idle_Map.Set_Idle (C.Self_ID);
         DSB_ISH;
         if C.Pending_Flags /= Flag_None or else Has_Any_Ready (C) then
            Idle_Map.Clear_Idle (C.Self_ID);
            Restore_DAIF (Saved);
            return;
         end if;
      end if;

      Asm (Template => "wfi", Volatile => True);

      if CPU_Topology.CPU_Count > 1 then
         Idle_Map.Clear_Idle (C.Self_ID);
      end if;
      Restore_DAIF (Saved);
   end Idle_Once;

   procedure Enter_IRQ is
      C : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
   begin
      C.In_IRQ := C.In_IRQ + 1;
      Compiler_Barrier;
   end Enter_IRQ;

   procedure On_Timer_IRQ is
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur_T : TCB
        with Import, Address => C.Current;
   begin
      C.Tick_Count := C.Tick_Count + 1;

      if C.Current = C.Idle_Task then
         if Has_Any_Ready (C) then
            C.Pending_Flags := C.Pending_Flags or Flag_Resched;
         end if;
         return;
      end if;

      case Cur_T.Tier is
         when Tier_Light =>
            if Cur_T.Priority = Prio_Light then
               if Cur_T.Ticks_Left > 0 then
                  Cur_T.Ticks_Left := Cur_T.Ticks_Left - 1;
               end if;
               if Cur_T.Ticks_Left = 0 then
                  Cur_T.Tier       := Tier_Elastic;
                  Cur_T.Priority   := Prio_Elastic;
                  Cur_T.Ticks_Left := Elastic_Quantum_Ticks;
                  Cur_T.Flags      := Cur_T.Flags or Task_Flag_Demoted;
                  C.Pending_Flags  := C.Pending_Flags or Flag_Resched;
               end if;
            end if;

         when Tier_Elastic | Tier_Heavy =>
            if Cur_T.Ticks_Left > 0 then
               Cur_T.Ticks_Left := Cur_T.Ticks_Left - 1;
            end if;
            if Cur_T.Ticks_Left = 0 then
               Cur_T.Ticks_Left := Quantum_For (Cur_T.Tier);
               C.Pending_Flags  := C.Pending_Flags or Flag_Quantum;
            end if;

         when Tier_Feather =>
            null;
      end case;

      if CPU_Topology.CPU_Count > 1
        and then C.Queues (Prio_Elastic).Head /= Null_Task
      then
         C.Pending_Flags := C.Pending_Flags or Flag_Balance;
      end if;
   end On_Timer_IRQ;

   procedure On_IPI_IRQ is
      C : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
   begin
      C.Pending_Flags := C.Pending_Flags or Flag_IPI;
   end On_IPI_IRQ;

   procedure Exit_IRQ is
      C     : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
      Cur_T : TCB
        with Import, Address => C.Current;
   begin
      Compiler_Barrier;
      if C.In_IRQ = 0 then
         return;
      end if;

      C.In_IRQ := C.In_IRQ - 1;
      if C.In_IRQ /= 0
        or else C.In_Feather /= 0
        or else Cur_T.Crit_Count /= 0
        or else C.Pending_Flags = Flag_None
      then
         return;
      end if;

      Drain_Pending;
   end Exit_IRQ;

   function Current_Task return Task_Handle is
      C : Per_CPU_Data
        with Import, Address => Per_CPU.Current_CPU_Addr;
   begin
      return C.Current;
   end Current_Task;

   function Current_CPU return CPU_ID is
   begin
      return Per_CPU.My_CPU_ID;
   end Current_CPU;

   function CPU_Count return Positive is
   begin
      return CPU_Topology.CPU_Count;
   end CPU_Count;

   function Active_Tasks (ID : CPU_ID) return Unsigned_32 is
      C : Per_CPU_Data
        with Import, Address => Per_CPU.Slot_Addr (ID);
   begin
      return Load_Acquire_U32 (C.Active_Count'Address);
   end Active_Tasks;

   function Task_Tier (Target : Task_Handle) return Weight_Tier is
      T : TCB
        with Import, Address => Target;
   begin
      return T.Tier;
   end Task_Tier;

   function Task_Priority (Target : Task_Handle) return Priority_Band is
      T : TCB
        with Import, Address => Target;
   begin
      return T.Priority;
   end Task_Priority;

   function Task_Flags (Target : Task_Handle) return Unsigned_32 is
      T : TCB
        with Import, Address => Target;
   begin
      return T.Flags;
   end Task_Flags;
end SWKT;
