with Interfaces;

package Exceptions is
   procedure Handle_Sync_Exception
     (ESR : Interfaces.Unsigned_64;
      ELR : Interfaces.Unsigned_64;
      FAR : Interfaces.Unsigned_64;
      SPSR : Interfaces.Unsigned_64)
     with Export,
          Convention    => C,
          External_Name => "handle_sync_exception";

   procedure Handle_IRQ
     with Export,
          Convention    => C,
          External_Name => "handle_irq";
end Exceptions;
