with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;

package body UART is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;

   UART_Base : constant := 16#FFFF_FFFC_0900_0000#;

   UARTDR : Unsigned_32
     with Volatile, Address => To_Address (UART_Base + 16#00#);
   UARTFR : Unsigned_32
     with Volatile, Address => To_Address (UART_Base + 16#18#);
   UARTIFLS : Unsigned_32
     with Volatile, Address => To_Address (UART_Base + 16#34#);
   UARTIMSC : Unsigned_32
     with Volatile, Address => To_Address (UART_Base + 16#38#);
   UARTICR : Unsigned_32
     with Volatile, Address => To_Address (UART_Base + 16#44#);

   TXFF_Mask : constant Unsigned_32 := Shift_Left (1, 5);
   RXFE_Mask : constant Unsigned_32 := Shift_Left (1, 4); -- Receive FIFO empty

   RX_IRQ_Mask : constant Unsigned_32 := Shift_Left (1, 4); -- RXIM / RXIC
   RT_IRQ_Mask : constant Unsigned_32 := Shift_Left (1, 6); -- RTIM / RTIC

   RX_Mask : constant Unsigned_32 := Unsigned_32 (RX_Buf_Size - 1);

   type RX_Ring is array (0 .. RX_Buf_Size - 1) of Unsigned_8;

   RX_Buf  : RX_Ring;
   RX_Head : Unsigned_32 := 0;
   RX_Tail : Unsigned_32 := 0;
   RX_Lock : aliased Unsigned_32 := 0
     with Alignment => 4;

   function Lock_RX return Unsigned_64 is
      Flags  : Unsigned_64;
      Val    : Unsigned_32;
      Status : Unsigned_32;
   begin
      Asm (Template =>
             "mrs   %0, daif" & ASCII.LF &
             "msr   daifset, #2" & ASCII.LF &
             "1: ldaxr %w1, [%3]" & ASCII.LF &
             "   cbnz  %w1, 2f" & ASCII.LF &
             "   mov   %w1, #1" & ASCII.LF &
             "   stlxr %w2, %w1, [%3]" & ASCII.LF &
             "   cbnz  %w2, 1b" & ASCII.LF &
             "   b     3f" & ASCII.LF &
             "2: wfe" & ASCII.LF &
             "   b     1b" & ASCII.LF &
             "3:",
           Outputs  =>
             (Unsigned_64'Asm_Output ("=&r", Flags),
              Unsigned_32'Asm_Output ("=&r", Val),
              Unsigned_32'Asm_Output ("=&r", Status)),
           Inputs   => System.Address'Asm_Input ("r", RX_Lock'Address),
           Clobber  => "cc,memory",
           Volatile => True);
      return Flags;
   end Lock_RX;

   procedure Unlock_RX (Flags : Unsigned_64) is
   begin
      Asm (Template =>
             "stlr wzr, [%1]" & ASCII.LF &
             "sev" & ASCII.LF &
             "msr  daif, %0",
           Inputs   =>
             (Unsigned_64'Asm_Input ("r", Flags),
              System.Address'Asm_Input ("r", RX_Lock'Address)),
           Clobber  => "memory",
           Volatile => True);
   end Unlock_RX;

   procedure Drain_HW_RX_Locked is
      B : Unsigned_8;
   begin
      while (UARTFR and RXFE_Mask) = 0 loop
         B := Unsigned_8 (UARTDR and 16#FF#);
         if (RX_Head - RX_Tail) < Unsigned_32 (RX_Buf_Size) then
            RX_Buf (Natural (RX_Head and RX_Mask)) := B;
            RX_Head := RX_Head + 1;
         end if;
      end loop;
   end Drain_HW_RX_Locked;

   procedure Store_Byte (Addr : Unsigned_64; C : Character) is
      Dst : Unsigned_8
        with Import, Address => To_Address (Integer_Address (Addr));
   begin
      Dst := Unsigned_8 (Character'Pos (C));
   end Store_Byte;

   procedure Flush_RX is
      Flags   : Unsigned_64;
      Discard : Unsigned_32;
      pragma Unreferenced (Discard);
   begin
      Flags := Lock_RX;
      while (UARTFR and RXFE_Mask) = 0 loop
         Discard := UARTDR;
      end loop;
      RX_Head := 0;
      RX_Tail := 0;
      Unlock_RX (Flags);
   end Flush_RX;

   procedure Enable_RX_IRQ is
      Flags : Unsigned_64;
   begin
      Flags := Lock_RX;
      UARTIFLS := 0; -- Trigger RX IRQ at 1/8 FIFO level
      UARTICR  := RX_IRQ_Mask or RT_IRQ_Mask;
      UARTIMSC := UARTIMSC or RX_IRQ_Mask or RT_IRQ_Mask;
      Unlock_RX (Flags);
   end Enable_RX_IRQ;

   procedure On_RX_IRQ is
      Flags : Unsigned_64;
   begin
      Flags := Lock_RX;
      Drain_HW_RX_Locked;
      UARTICR := RX_IRQ_Mask or RT_IRQ_Mask;
      Unlock_RX (Flags);
   end On_RX_IRQ;

   function Try_Get_Char (C : out Character) return Boolean is
      Flags : Unsigned_64;
   begin
      Flags := Lock_RX;
      Drain_HW_RX_Locked;

      if RX_Head = RX_Tail then
         Unlock_RX (Flags);
         C := ASCII.NUL;
         return False;
      end if;

      C := Character'Val (Natural (RX_Buf (Natural (RX_Tail and RX_Mask))));
      RX_Tail := RX_Tail + 1;
      Unlock_RX (Flags);
      return True;
   end Try_Get_Char;

   function Get_Char return Character is
      C : Character;
   begin
      while not Try_Get_Char (C) loop
         Asm ("yield", Volatile => True);
      end loop;
      return C;
   end Get_Char;

   function Read_Console
     (Buf_VA   : Unsigned_64;
      Len      : Unsigned_64;
      Raw_Mode : Boolean := False) return Integer_64
   is
      Count : Unsigned_64 := 0;
      C     : Character;
   begin
      if Len = 0 then
         return 0;
      end if;
      if Buf_VA = 0 then
         return -1;
      end if;

      if Raw_Mode then
         while not Try_Get_Char (C) loop
            Asm ("yield", Volatile => True);
         end loop;
         Store_Byte (Buf_VA, C);
         Count := 1;

         while Count < Len and then Try_Get_Char (C) loop
            Store_Byte (Buf_VA + Count, C);
            Count := Count + 1;
         end loop;

         return Integer_64 (Count);
      end if;

      while Count < Len loop
         while not Try_Get_Char (C) loop
            Asm ("yield", Volatile => True);
         end loop;

         if C = ASCII.CR or else C = ASCII.LF then
            Put_Char (ASCII.CR);
            Put_Char (ASCII.LF);
            Store_Byte (Buf_VA + Count, ASCII.LF);
            Count := Count + 1;
            exit;
         elsif C = ASCII.BS or else C = ASCII.DEL then
            if Count > 0 then
               Count := Count - 1;
               Put_Char (ASCII.BS);
               Put_Char (' ');
               Put_Char (ASCII.BS);
            end if;
         elsif C = ASCII.EOT then
            exit;
         elsif C = ASCII.HT
           or else (Character'Pos (C) >= 32 and then Character'Pos (C) <= 126)
         then
            Store_Byte (Buf_VA + Count, C);
            Count := Count + 1;
            Put_Char (C);
         end if;
      end loop;

      return Integer_64 (Count);
   end Read_Console;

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
