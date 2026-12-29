with Interfaces;
with System;

package SWKT_Atomics is
   use Interfaces;

   procedure Compiler_Barrier;
   procedure DSB_ISHST;
   procedure DSB_ISH;

   function Load_Acquire_U32 (Addr : System.Address) return Unsigned_32;
   procedure Store_Release_U32 (Addr : System.Address; Val : Unsigned_32);

   function Load_Acquire_U64 (Addr : System.Address) return Unsigned_64;
   procedure Store_Release_U64 (Addr : System.Address; Val : Unsigned_64);

   function CAS_U64
     (Addr     : System.Address;
      Expected : Unsigned_64;
      Desired  : Unsigned_64) return Boolean;

   function Fetch_Or_U64
     (Addr : System.Address;
      Mask : Unsigned_64) return Unsigned_64;

   function Fetch_And_U64
     (Addr : System.Address;
      Mask : Unsigned_64) return Unsigned_64;

   function Fetch_Add_U32
     (Addr      : System.Address;
      Delta_Val : Unsigned_32) return Unsigned_32;

   function CTZ_U64 (Val : Unsigned_64) return Natural;

   function Save_And_Mask_IRQ return Unsigned_64;
   procedure Restore_DAIF (Saved : Unsigned_64);
end SWKT_Atomics;
