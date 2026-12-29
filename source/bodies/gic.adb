with Interfaces;
with System;
with System.Storage_Elements;

package body GIC is
   use Interfaces;
   use System.Storage_Elements;

   GICD_Base : constant := 16#0800_0000#;
   GICC_Base : constant := 16#0801_0000#;

   GICD_CTLR : Unsigned_32
     with Volatile, Address => To_Address (GICD_Base + 16#000#);
   GICD_ISENABLER0 : Unsigned_32
     with Volatile, Address => To_Address (GICD_Base + 16#100#);

   GICC_CTLR : Unsigned_32
     with Volatile, Address => To_Address (GICC_Base + 16#000#);
   GICC_PMR  : Unsigned_32
     with Volatile, Address => To_Address (GICC_Base + 16#004#);
   GICC_IAR  : Unsigned_32
     with Volatile, Address => To_Address (GICC_Base + 16#00C#);
   GICC_EOIR : Unsigned_32
     with Volatile, Address => To_Address (GICC_Base + 16#010#);

   procedure Init is
   begin
      GICD_CTLR := 1;
      GICC_PMR  := 16#FF#;
      GICC_CTLR := 1;
   end Init;

   procedure Enable_IRQ (INTID : Natural) is
   begin
      GICD_ISENABLER0 := Shift_Left (1, INTID);
   end Enable_IRQ;

   function Acknowledge_IRQ return Unsigned_32 is
   begin
      return GICC_IAR;
   end Acknowledge_IRQ;

   procedure End_IRQ (IAR : Unsigned_32) is
   begin
      GICC_EOIR := IAR;
   end End_IRQ;
end GIC;
