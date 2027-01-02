with Interfaces;
with SWKT_Types;

package Log_Ring is
   use Interfaces;
   use SWKT_Types;

   type Record_Kind is (Kind_None, Kind_Tick, Kind_Event);

   type Log_Entry is record
   Kind  : Record_Kind;
   CPU   : CPU_ID;
   Seq   : Unsigned_64;
   Value : Unsigned_64;
end record;

   --  Call once on Core 0 before secondary cores start.
   procedure Init (Max_CPUs : Positive);

   --  Lock-free producer: writes only to calling core's own ring.
   procedure Push (Kind : Record_Kind; Seq : Unsigned_64; Value : Unsigned_64);

   --  Single-consumer (Core 0 only): drains up to Budget entries to UART.
   procedure Drain_To_UART (Budget : Natural := 16);
end Log_Ring;
