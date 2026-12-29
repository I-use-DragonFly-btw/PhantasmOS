with Interfaces;
with SWKT_Types;

package SWKT_Mem is
   use Interfaces;
   use SWKT_Types;

   --  Per-CPU lockless TCB pool (carves 4 KB pages into 64-byte-aligned TCBs)
   function Alloc_TCB
     (Home      : CPU_ID;
      Free_List : in out Task_Handle) return Task_Handle;

   procedure Free_TCB
     (Free_List : in out Task_Handle;
      Handle    : Task_Handle);

   --  Per-CPU lockless lazy FP/SIMD buffer pool (576 B slots from 4 KB pages)
   function Alloc_FP_State (Free_List : in out Unsigned_64) return Unsigned_64;
   procedure Free_FP_State (Free_List : in out Unsigned_64; Buf : Unsigned_64);

   --  Tier-aware stack allocation / reclamation (single hook for Heap / MMU guards)
   function Default_Stack_For (Tier : Weight_Tier) return Unsigned_64;
   function Alloc_Stack (Size : Unsigned_64) return Unsigned_64;
   procedure Free_Stack (Base : Unsigned_64; Size : Unsigned_64);
end SWKT_Mem;
