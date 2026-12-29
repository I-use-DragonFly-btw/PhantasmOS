with Interfaces;

package DTB is
   type DTB_Info is record
      Found    : Interfaces.Unsigned_64;
      RAM_Base : Interfaces.Unsigned_64;
      RAM_Size : Interfaces.Unsigned_64;
      DTB_Addr : Interfaces.Unsigned_64;
      DTB_Size : Interfaces.Unsigned_64;
   end record
     with Convention => C;

   Boot_Info : DTB_Info
     with Import,
          Convention    => C,
          External_Name => "boot_dtb_info";
end DTB;
