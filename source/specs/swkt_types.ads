with Interfaces;
with System;

package SWKT_Types is
   pragma Pure;

   use Interfaces;

   subtype CPU_ID is Natural;
   No_CPU : constant Natural := Natural'Last;

   subtype Task_Handle is System.Address;
   function Null_Task return Task_Handle is (System.Null_Address)
     with Inline;

   type Weight_Tier is
     (Tier_Feather,  -- Zero-stack run-to-completion continuation
      Tier_Light,    -- Pinned cooperative kernel thread with runaway budget
      Tier_Elastic,  -- Time-sliced kernel thread eligible for idle push
      Tier_Heavy);   -- Large-stack / lazy-FP / EL0-ready thread

   type Priority_Band is
     (Prio_Idle,
      Prio_User,
      Prio_Elastic,
      Prio_Light,
      Prio_Interrupt);

   type Task_State is
     (State_Unused,
      State_Ready,
      State_Running,
      State_Blocked,
      State_Migrating,
      State_Zombie);

   --  TCB flags
   Task_Flag_None    : constant Unsigned_32 := 0;
   Task_Flag_Demoted : constant Unsigned_32 := 1;

   --  Default budgets & stack sizes
   Light_Budget_Ticks    : constant Unsigned_32 := 50;
   Elastic_Quantum_Ticks : constant Unsigned_32 := 5;
   User_Quantum_Ticks    : constant Unsigned_32 := 4;

   Feather_Stack_Size : constant Unsigned_64 := 16#2000#; --  8 KB per CPU
   Light_Stack_Size   : constant Unsigned_64 := 16#2000#; --  8 KB
   Elastic_Stack_Size : constant Unsigned_64 := 16#4000#; -- 16 KB
   Heavy_Stack_Size   : constant Unsigned_64 := 16#8000#; -- 32 KB

   FP_Slot_Bytes : constant Unsigned_64 := 576; -- 528 B state rounded to 64 B

   --  Per-CPU deferred flags (written locally; IRQs masked when clearing)
   Flag_None    : constant Unsigned_32 := 0;
   Flag_Resched : constant Unsigned_32 := 1;
   Flag_IPI     : constant Unsigned_32 := 2;
   Flag_Feather : constant Unsigned_32 := 4;
   Flag_Quantum : constant Unsigned_32 := 8;
   Flag_Balance : constant Unsigned_32 := 16;

   --  Cross-CPU MPSC inbox message operations
   IPI_Nop         : constant Unsigned_32 := 0;
   IPI_Wakeup      : constant Unsigned_32 := 1;
   IPI_Migrate_In  : constant Unsigned_32 := 2;
   IPI_Run_Feather : constant Unsigned_32 := 3;
   IPI_Reclaim     : constant Unsigned_32 := 4;

   type IPI_Message is record
      Op     : Unsigned_32 := IPI_Nop;
      Pad    : Unsigned_32 := 0;
      Target : Task_Handle := Null_Task;
      Arg1   : Unsigned_64 := 0;
      Arg2   : Unsigned_64 := 0;
   end record
     with Alignment => 8;

   type TCB is record
      Saved_SP     : Unsigned_64   := 0;
      Stack_Base   : Unsigned_64   := 0;
      Stack_Size   : Unsigned_64   := 0;
      FP_State     : Unsigned_64   := 0;
      User_TTBR0   : Unsigned_64   := 0;
      Prev         : Task_Handle   := Null_Task;
      Next         : Task_Handle   := Null_Task;
      Ticks_Left   : Unsigned_32   := 0;
      Owner_CPU    : Unsigned_32   := 0;
      Home_CPU     : Unsigned_32   := 0;
      Crit_Count   : Unsigned_32   := 0;
      Flags        : Unsigned_32   := Task_Flag_None;
      Wake_Pending : Unsigned_32   := 0;
      ASID         : Unsigned_16   := 0;
      Owns_Stack   : Boolean       := False;
      Has_FP       : Boolean       := False;
      Tier         : Weight_Tier   := Tier_Light;
      Priority     : Priority_Band := Prio_Light;
      State        : Task_State    := State_Unused;
   end record
     with Alignment => 8;

   type Run_Queue is record
      Head : Task_Handle := Null_Task;
      Tail : Task_Handle := Null_Task;
   end record;

   type Run_Queue_Array is array (Priority_Band) of Run_Queue;

   Feather_Capacity : constant := 32; -- Power of 2
   Feather_Mask     : constant Unsigned_32 := Unsigned_32 (Feather_Capacity - 1);

   type Feather_Entry is record
      Fn  : Unsigned_64 := 0;
      Arg : Unsigned_64 := 0;
   end record;

   type Feather_Ring is array (0 .. Feather_Capacity - 1) of Feather_Entry;

   type Per_CPU_Data is record
      Self_ID                : CPU_ID          := 0;
      Online                 : Unsigned_32     := 0;
      Current                : Task_Handle     := Null_Task;
      Idle_Task              : Task_Handle     := Null_Task;
      Active_FP_Task         : Task_Handle     := Null_Task;
      Pending_Reap           : Task_Handle     := Null_Task;
      Pending_Migrate        : Task_Handle     := Null_Task;
      Pending_Migrate_Target : CPU_ID          := 0;
      TCB_Free_List          : Task_Handle     := Null_Task;
      FP_Free_List           : Unsigned_64     := 0;
      Feather_Stack_Base     : Unsigned_64     := 0;
      Feather_Stack_Top      : Unsigned_64     := 0;
      In_IRQ                 : Unsigned_32     := 0;
      In_Feather             : Unsigned_32     := 0;
      Pending_Flags          : Unsigned_32     := Flag_None
        with Volatile;
      Active_Count           : Unsigned_32     := 0;
      Tick_Count             : Unsigned_64     := 0;
      Dropped_Feathers       : Unsigned_64     := 0;
      Feather_Head           : Unsigned_32     := 0;
      Feather_Tail           : Unsigned_32     := 0;
      Feathers               : Feather_Ring    := (others => (0, 0));
      Queues                 : Run_Queue_Array := (others => (Null_Task, Null_Task));
   end record
     with Alignment => 64;
end SWKT_Types;
