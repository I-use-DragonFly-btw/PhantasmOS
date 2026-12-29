with Interfaces;

package MMU is
   function Init
     (RAM_Base : Interfaces.Unsigned_64;
      RAM_Size : Interfaces.Unsigned_64) return Boolean;

   function Is_Enabled return Boolean;

   function Tables_Allocated return Interfaces.Unsigned_64;
end MMU;
