with Interfaces;
with System;
with SWKT_Types;

package Per_CPU is
   use Interfaces;
   use SWKT_Types;

   IPI_SGI_ID : constant := 0;

   function Init_Pool (Count : Positive) return Boolean;
   function Slot_Addr (ID : CPU_ID) return System.Address;

   procedure Bind_CPU (ID : CPU_ID; Idle : Task_Handle; F_Stack_Base : Unsigned_64);
   function Current_CPU_Addr return System.Address;
   function My_CPU_ID return CPU_ID;
   function Online_CPU_Count return Unsigned_32;

   --  No-op while single-core; routes by MPIDR affinity once MP is enabled
   procedure Send_IPI (Target : CPU_ID);
end Per_CPU;
