with Interfaces;

package UART is
   procedure Put_Char (C : Character);
   procedure Put_String (S : String);
   procedure Put_Hex (Value : Interfaces.Unsigned_64);

   procedure Flush_RX;
   function Get_Char return Character;
end UART;
