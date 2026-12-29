with SWKT_Types;

package SWKT_FP is
   use SWKT_Types;

   --  Disables FP/SIMD trapping gate (CPACR_EL1.FPEN = 00) on current CPU
   procedure Init_CPU;

   --  Called in Post_Switch: enables FPEN only if Next owns live HW state
   procedure On_Switch_In (C : in out Per_CPU_Data; Next : Task_Handle);

   --  Called before migrating or exiting Task
   procedure Flush_If_Active (C : in out Per_CPU_Data; Task_Ptr : Task_Handle);
   procedure Discard_If_Active (C : in out Per_CPU_Data; Task_Ptr : Task_Handle);

   --  Hook for synchronous exception EC = 0x07 (do NOT advance ELR_EL1)
   function Handle_Trap return Boolean;
end SWKT_FP;
