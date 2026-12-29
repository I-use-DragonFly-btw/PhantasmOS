with Heap;
with Interfaces;
with System;

package Slab is
   procedure Init;

   -- Allocates from power-of-two sub-page slabs (16 B .. 2048 B).
   -- Requests > 2048 B delegate directly to Heap.Alloc (Which, Bytes).
   function Alloc
     (Bytes : Interfaces.Unsigned_64;
      Which : Heap.Heap_ID := Heap.Low_Heap) return System.Address;

   -- Frees a slab object or transparently delegates > 2048 B blocks to Heap.Free.
   procedure Free (Addr : System.Address);

   function Active_Slabs return Interfaces.Unsigned_64;
   function Active_Objects return Interfaces.Unsigned_64;
   function Meta_Bytes return Interfaces.Unsigned_64;
end Slab;
