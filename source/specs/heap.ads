with Interfaces;
with System;

package Heap is
   Page_Size : constant Interfaces.Unsigned_64 := 4096;

   type Heap_ID is (Low_Heap, High_Heap);

   procedure Init
     (Pool_Start : System.Address;
      Pool_End   : System.Address);

   -- Allocates a 4 KB-aligned block rounded up to a 4 KB multiple.
   -- Returns System.Null_Address on zero size, overflow, or exhaustion.
   function Alloc
     (Which : Heap_ID;
      Bytes : Interfaces.Unsigned_64) return System.Address;

   -- Automatically resolves which heap owns Addr.
   procedure Free (Addr : System.Address);

   function Gap_Bytes return Interfaces.Unsigned_64;
   function Used_Bytes (Which : Heap_ID) return Interfaces.Unsigned_64;

   -- Dynamic descriptor page overhead drawn from the shared RAM gap (excludes static page 1).
   function Meta_Bytes (Which : Heap_ID) return Interfaces.Unsigned_64;
   function Entry_Count (Which : Heap_ID) return Interfaces.Unsigned_64;
end Heap;
