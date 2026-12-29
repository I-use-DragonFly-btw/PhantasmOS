with Interfaces;
with System;
with SWKT_Types;

package SWKT is
   use Interfaces;
   use SWKT_Types;

   --  Boot-core initialization: DTB /cpus -> Idle_Map -> MPSC -> Per_CPU -> CPU 0
   function Init_Boot_System
     (DTB_Addr          : System.Address;
      DTB_Size          : Unsigned_64;
      Boot_Stack_Bottom : System.Address;
      Boot_Stack_Top    : System.Address) return Boolean;

   --  Call on each secondary core during SMP bring-up
   function Init_CPU
     (ID                : CPU_ID;
      Boot_Stack_Bottom : System.Address;
      Boot_Stack_Top    : System.Address) return Boolean;

   --  Per-thread lockless critical sections (no DAIF masking on fast path)
   procedure Crit_Enter;
   procedure Crit_Exit;

   --  Feather continuations: zero-stack, run-to-completion, non-blocking
   --  Fn_Addr points to: procedure Fn (Arg : Unsigned_64) with Convention => C;
   function Post_Feather_Local
     (Fn_Addr : System.Address;
      Arg     : Unsigned_64) return Boolean;

   function Post_Feather_On
     (Target  : CPU_ID;
      Fn_Addr : System.Address;
      Arg     : Unsigned_64) return Boolean;

   --  Spawn Light, Elastic, or Heavy thread (Stack_Size = 0 uses tier default)
   function Spawn
     (Entry_Addr : System.Address;
      Arg        : Unsigned_64;
      Tier       : Weight_Tier := Tier_Light;
      Stack_Size : Unsigned_64 := 0;
      User_TTBR0 : Unsigned_64 := 0;
      ASID       : Unsigned_16 := 0) return Task_Handle;

   procedure Yield;
   procedure Block_Self;
   function Wakeup (Target : Task_Handle) return Boolean;
   function Migrate_Self (Target : CPU_ID) return Boolean;

   procedure Exit_Current
     with Export, Convention => C, External_Name => "swkt_exit_current";

   --  Race-free WFI idle step for each core's boot/idle task
   procedure Idle_Once;

   --  IRQ integration
   procedure Enter_IRQ;
   procedure On_Timer_IRQ;
   procedure On_IPI_IRQ;
   procedure Exit_IRQ;

   --  Inspection helpers
   function Current_Task return Task_Handle;
   function Current_CPU return CPU_ID;
   function CPU_Count return Positive;
   function Active_Tasks (ID : CPU_ID) return Unsigned_32;
   function Task_Tier (Target : Task_Handle) return Weight_Tier;
   function Task_Priority (Target : Task_Handle) return Priority_Band;
   function Task_Flags (Target : Task_Handle) return Unsigned_32;
end SWKT;
