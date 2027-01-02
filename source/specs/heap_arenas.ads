with Interfaces;
with System;
with SWKT_Types;

package Heap_Arenas is
   use Interfaces;
   use SWKT_Types;

   --  Call ONCE on Core 0 (single-core) before any secondary core starts.
   --  Carves disjoint page-aligned arenas for Cores 1 .. Count-1 from Heap.
   function Init (Count : Positive; Bytes_Per_CPU : Unsigned_64 := 16#0020_0000#) return Boolean;

   --  Lockless allocation strictly from the calling core's private arena.
   function Alloc (Size : Unsigned_64) return System.Address;

   --  Lockless free. If Addr belongs to the calling core, returns it to the
   --  local freelist immediately. If it belongs to another core, caller can
   --  route it via that core's MPSC_Inbox (IPI_Free) or ignore until wired.
   procedure Free (Addr : System.Address);

   function Owner_Of (Addr : System.Address) return CPU_ID;
end Heap_Arenas;
