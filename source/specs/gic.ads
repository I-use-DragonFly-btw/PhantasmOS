with Interfaces;

package GIC is
   procedure Init;
   procedure Enable_IRQ (INTID : Natural);
   function Acknowledge_IRQ return Interfaces.Unsigned_32;
   procedure End_IRQ (IAR : Interfaces.Unsigned_32);
end GIC;
