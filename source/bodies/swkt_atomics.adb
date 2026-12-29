with System.Machine_Code;
with System.Storage_Elements;

package body SWKT_Atomics is
   use System.Machine_Code;
   use System.Storage_Elements;

   function Raw_Load_Acquire_U32 (Addr : Unsigned_64) return Unsigned_32
     with Import, Convention => C, External_Name => "swkt_load_acquire_u32";

   procedure Raw_Store_Release_U32 (Addr : Unsigned_64; Val : Unsigned_32)
     with Import, Convention => C, External_Name => "swkt_store_release_u32";

   function Raw_Load_Acquire_U64 (Addr : Unsigned_64) return Unsigned_64
     with Import, Convention => C, External_Name => "swkt_load_acquire_u64";

   procedure Raw_Store_Release_U64 (Addr : Unsigned_64; Val : Unsigned_64)
     with Import, Convention => C, External_Name => "swkt_store_release_u64";

   function Raw_CAS_U64
     (Addr     : Unsigned_64;
      Expected : Unsigned_64;
      Desired  : Unsigned_64) return Unsigned_32
     with Import, Convention => C, External_Name => "swkt_cas_u64";

   function Raw_Fetch_Or_U64
     (Addr : Unsigned_64;
      Mask : Unsigned_64) return Unsigned_64
     with Import, Convention => C, External_Name => "swkt_fetch_or_u64";

   function Raw_Fetch_And_U64
     (Addr : Unsigned_64;
      Mask : Unsigned_64) return Unsigned_64
     with Import, Convention => C, External_Name => "swkt_fetch_and_u64";

   function Raw_Fetch_Add_U32
     (Addr      : Unsigned_64;
      Delta_Val : Unsigned_32) return Unsigned_32
     with Import, Convention => C, External_Name => "swkt_fetch_add_u32";

   function Raw_CTZ_U64 (Val : Unsigned_64) return Unsigned_32
     with Import, Convention => C, External_Name => "swkt_ctz_u64";

   procedure Compiler_Barrier is
   begin
      Asm (Template => "", Clobber => "memory", Volatile => True);
   end Compiler_Barrier;

   procedure DSB_ISHST is
   begin
      Asm (Template => "dsb ishst", Clobber => "memory", Volatile => True);
   end DSB_ISHST;

   procedure DSB_ISH is
   begin
      Asm (Template => "dsb ish", Clobber => "memory", Volatile => True);
   end DSB_ISH;

   function Load_Acquire_U32 (Addr : System.Address) return Unsigned_32 is
   begin
      return Raw_Load_Acquire_U32 (Unsigned_64 (To_Integer (Addr)));
   end Load_Acquire_U32;

   procedure Store_Release_U32 (Addr : System.Address; Val : Unsigned_32) is
   begin
      Raw_Store_Release_U32 (Unsigned_64 (To_Integer (Addr)), Val);
   end Store_Release_U32;

   function Load_Acquire_U64 (Addr : System.Address) return Unsigned_64 is
   begin
      return Raw_Load_Acquire_U64 (Unsigned_64 (To_Integer (Addr)));
   end Load_Acquire_U64;

   procedure Store_Release_U64 (Addr : System.Address; Val : Unsigned_64) is
   begin
      Raw_Store_Release_U64 (Unsigned_64 (To_Integer (Addr)), Val);
   end Store_Release_U64;

   function CAS_U64
     (Addr     : System.Address;
      Expected : Unsigned_64;
      Desired  : Unsigned_64) return Boolean
   is
   begin
      return Raw_CAS_U64 (Unsigned_64 (To_Integer (Addr)), Expected, Desired) /= 0;
   end CAS_U64;

   function Fetch_Or_U64
     (Addr : System.Address;
      Mask : Unsigned_64) return Unsigned_64
   is
   begin
      return Raw_Fetch_Or_U64 (Unsigned_64 (To_Integer (Addr)), Mask);
   end Fetch_Or_U64;

   function Fetch_And_U64
     (Addr : System.Address;
      Mask : Unsigned_64) return Unsigned_64
   is
   begin
      return Raw_Fetch_And_U64 (Unsigned_64 (To_Integer (Addr)), Mask);
   end Fetch_And_U64;

   function Fetch_Add_U32
     (Addr      : System.Address;
      Delta_Val : Unsigned_32) return Unsigned_32
   is
   begin
      return Raw_Fetch_Add_U32 (Unsigned_64 (To_Integer (Addr)), Delta_Val);
   end Fetch_Add_U32;

   function CTZ_U64 (Val : Unsigned_64) return Natural is
   begin
      return Natural (Raw_CTZ_U64 (Val));
   end CTZ_U64;

   function Save_And_Mask_IRQ return Unsigned_64 is
      Saved : Unsigned_64;
   begin
      Asm (Template =>
             "mrs %0, daif" & ASCII.LF &
             "msr daifset, #2",
           Outputs  => Unsigned_64'Asm_Output ("=r", Saved),
           Clobber  => "memory",
           Volatile => True);
      return Saved;
   end Save_And_Mask_IRQ;

   procedure Restore_DAIF (Saved : Unsigned_64) is
   begin
      Asm (Template => "msr daif, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Saved),
           Clobber  => "memory",
           Volatile => True);
   end Restore_DAIF;
end SWKT_Atomics;
