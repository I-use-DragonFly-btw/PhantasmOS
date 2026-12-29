with Interfaces;
with System;
with System.Storage_Elements;

package body Symbols is
   use Interfaces;
   use System;
   use System.Storage_Elements;

   type Symbol_Entry is record
      Addr : Unsigned_64;
      Name : System.Address;
   end record
     with Convention => C;

   Symtab_Count : Unsigned_64
     with Import,
          Convention    => C,
          External_Name => "symtab_count";

   Symtab_Entries : Symbol_Entry
     with Import,
          Convention    => C,
          External_Name => "symtab_entries";

   Text_End : Character
     with Import,
          Convention    => C,
          External_Name => "__text_end";

   function Entry_At (Index : Unsigned_64) return Symbol_Entry is
      Offset : constant Storage_Offset :=
        Storage_Offset (Index) * (Symbol_Entry'Size / 8);
      Item : Symbol_Entry
        with Import,
             Address => Symtab_Entries'Address + Offset;
   begin
      return Item;
   end Entry_At;

   function Lookup (Addr : Unsigned_64) return System.Address is
      Low  : Unsigned_64;
      High : Unsigned_64;
      Mid  : Unsigned_64;
   begin
      if Symtab_Count = 0 then
         return System.Null_Address;
      end if;

      if Addr >= Unsigned_64 (To_Integer (Text_End'Address)) then
         return System.Null_Address;
      end if;

      if Addr < Entry_At (0).Addr then
         return System.Null_Address;
      end if;

      Low  := 0;
      High := Symtab_Count - 1;

      while Low < High loop
         -- Upper midpoint prevents stalling when High = Low + 1
         Mid := Low + (High - Low + 1) / 2;
         if Entry_At (Mid).Addr <= Addr then
            Low := Mid;
         else
            High := Mid - 1;
         end if;
      end loop;

      return Entry_At (Low).Name;
   end Lookup;
end Symbols;
