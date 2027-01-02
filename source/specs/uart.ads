with Interfaces;

package UART is
   UART0_INTID : constant Natural := 33; -- PL011 UART0 SPI on QEMU virt (32 + 1)
   RX_Buf_Size : constant := 256;        -- Power of two

   procedure Put_Char (C : Character);
   procedure Put_String (S : String);
   procedure Put_Hex (Value : Interfaces.Unsigned_64);

   procedure Flush_RX;
   function Get_Char return Character;

   --  Enables PL011 RX/RT interrupts (caller enables UART0_INTID in GIC)
   procedure Enable_RX_IRQ;

   --  IRQ handler: drains hardware RX FIFO into the ring buffer and clears IRQ
   procedure On_RX_IRQ;

   --  Non-blocking pull (drains hardware RX FIFO into ring buffer first)
   function Try_Get_Char (C : out Character) return Boolean;

   --  Reads up to Len bytes into Buf_VA.
   --  Raw_Mode = True  (FD_Dev_In):  raw bytes, no echo or line editing.
   --  Raw_Mode = False (FD_Prog_In): canonical line mode with echo, CR->LF,
   --                                 and BS/DEL editing.
   function Read_Console
     (Buf_VA   : Interfaces.Unsigned_64;
      Len      : Interfaces.Unsigned_64;
      Raw_Mode : Boolean := False) return Interfaces.Integer_64;
end UART;
