with Interfaces;

package MMU is
   function Init
     (RAM_Base : Interfaces.Unsigned_64;
      RAM_Size : Interfaces.Unsigned_64) return Boolean;
      
      function Kernel_TTBR1_PA return Interfaces.Unsigned_64;
   function User_TTBR0_PA return Interfaces.Unsigned_64;
   function Boot_TTBR0_PA return Interfaces.Unsigned_64;

   function Is_Enabled return Boolean;
   
   function Map_User_Code_4K (Addr : Interfaces.Unsigned_64) return Boolean;
   function Map_User_Data_4K (Addr : Interfaces.Unsigned_64) return Boolean;
   function Map_User_Data_VA_4K
     (L1_PA   : Interfaces.Unsigned_64;
      User_VA : Interfaces.Unsigned_64;
      Page_PA : Interfaces.Unsigned_64) return Boolean;
      
      function Create_User_L1 return Interfaces.Unsigned_64;

   function Clone_User_Space
     (Src_L1_PA : Interfaces.Unsigned_64) return Interfaces.Unsigned_64;

   procedure Free_User_Space
     (L1_PA           : Interfaces.Unsigned_64;
      Free_Leaf_Pages : Boolean);

   function Map_User_Code_VA_4K
     (L1_PA   : Interfaces.Unsigned_64;
      User_VA : Interfaces.Unsigned_64;
      Page_PA : Interfaces.Unsigned_64) return Boolean;

   procedure Sync_Code_Page_4K (Page_VA : Interfaces.Unsigned_64);
   procedure Broadcast_Icache_Flush;

   function Tables_Allocated return Interfaces.Unsigned_64;
end MMU;
