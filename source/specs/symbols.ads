with Interfaces;
with System;

package Symbols is
   -- Returns address of a NUL-terminated symbol name, or System.Null_Address.
   function Lookup (Addr : Interfaces.Unsigned_64) return System.Address;
end Symbols;
