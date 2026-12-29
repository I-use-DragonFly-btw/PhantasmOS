with Interfaces;
with System;
with SWKT_Types;

package CPU_Topology is
   use Interfaces;
   use SWKT_Types;

   --  Walks DTB /cpus node dynamically; falls back to boot core (count = 1).
   --  Boot core's MPIDR_EL1 affinity is always assigned logical CPU_ID 0.
   procedure Init_From_DTB
     (DTB_Addr : System.Address;
      DTB_Size : Unsigned_64);

   function Is_Initialized return Boolean;
   function CPU_Count return Positive;
   function Affinity_Of (ID : CPU_ID) return Unsigned_64;
   function Lookup_CPU_ID (Affinity : Unsigned_64) return CPU_ID;
   function Read_My_Affinity return Unsigned_64;
end CPU_Topology;
