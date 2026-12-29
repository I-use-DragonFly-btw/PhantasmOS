with Interfaces;
with System;
with System.Storage_Elements;

package body UART is
   use Interfaces;
   use System.Storage_Elements;

   UART_Base : constant := 16#0900_0000#;

   UARTDR : Unsigned_32
     with Volatile, Address => To_Address (UART_Base + 16#00#);

   UARTFR : Unsigned_32
     with Volatile, Address => To_Address (UART_Base + 16#18#);

   TXFF_Mask : constant Unsigned_32 := Shift_Left (1, 5);
   RXFE_Mask : constant Unsigned_32 := Shift_Left (1, 4); -- Bit 4: Receive FIFO empty

   procedure Flush_RX is
      Discard : Unsigned_32;
      pragma Unreferenced (Discard);
   begin
      while (UARTFR and RXFE_Mask) = 0 loop
         Discard := UARTDR;
      end loop;
   end Flush_RX;

   function Get_Char return Character is
   begin
      while (UARTFR and RXFE_Mask) /= 0 loop
         null;
      end loop;

      return Character'Val (Natural (UARTDR and 16#FF#));
   end Get_Char;

   procedure Put_Char (C : Character) is
   begin
      while (UARTFR and TXFF_Mask) /= 0 loop
         null;
      end loop;
      UARTDR := Unsigned_32 (Character'Pos (C));
   end Put_Char;

   procedure Put_String (S : String) is
   begin
      for C of S loop
         if C = ASCII.LF then
            Put_Char (ASCII.CR);
         end if;
         Put_Char (C);
      end loop;
   end Put_String;

   procedure Put_Hex (Value : Unsigned_64) is
      Hex_Digits : constant array (0 .. 15) of Character := "0123456789ABCDEF";
      Nibble     : Natural;
   begin
      Put_String ("0x");
      for I in reverse 0 .. 15 loop
         Nibble := Natural (Shift_Right (Value, I * 4) and 16#F#);
         Put_Char (Hex_Digits (Nibble));
      end loop;
   end Put_Hex;
end UART;
