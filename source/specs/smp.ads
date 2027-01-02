with Interfaces;
with SWKT_Types;

package SMP is
   use Interfaces;
   use SWKT_Types;

   --  Called ONCE on Core 0 after SWKT.Init_Boot_System, GIC.Init, Timer.Init,
   --  and Heap_Arenas.Init. Allocates boot stacks and issues PSCI CPU_ON for
   --  logical CPUs 1 .. CPU_Count - 1.
   procedure Start_Secondary_CPUs (CPU_Count : Positive);

   --  Entry point jumped to by secondary_entry in psci_secondary.S.
   procedure Secondary_Main (ID : Unsigned_64)
     with Export,
          Convention    => C,
          External_Name => "swkt_secondary_main";
end SMP;
