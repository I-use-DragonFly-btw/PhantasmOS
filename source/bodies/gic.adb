with Interfaces;
with System;
with System.Storage_Elements;

package body GIC is
   use Interfaces;
   use System.Storage_Elements;

   GICD_Base : constant := 16#FFFF_FFFC_0800_0000#;
   GICC_Base : constant := 16#FFFF_FFFC_0801_0000#;

   GICD_CTLR : Unsigned_32
     with Volatile, Address => To_Address (GICD_Base + 16#000#);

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
      Reg_Off : Integer_Address;
      Bit     : Natural;
   begin
      if INTID >= 1020 then
         return;
      end if;

      --  SPIs (INTID >= 32) must be routed to a target CPU before enabling
      if INTID >= 32 then
         declare
            Target_Reg : Unsigned_8
              with Volatile,
                   Address => To_Address (GICD_Base + 16#800# + Integer_Address (INTID));
         begin
            Target_Reg := 16#01#; -- Route to CPU 0
         end;
      end if;

      Reg_Off := 16#100# + Integer_Address ((INTID / 32) * 4);
      Bit     := INTID mod 32;

      declare
         ISENABLER : Unsigned_32
           with Volatile, Address => To_Address (GICD_Base + Reg_Off);
      begin
         ISENABLER := Shift_Left (Unsigned_32 (1), Bit);
      end;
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
