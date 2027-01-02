with Interfaces;
with SWKT_Types;

package SMP_Test is
   use Interfaces;
   use SWKT_Types;

   --  Call from Core 0 after SMP.Start_Secondary_CPUs and IRQs are enabled.
   --  Waits for all CPUs to come online, then runs:
   --    1) Cross-core Feather dispatch via MPSC_Inbox + GICv2 SGI 0
   --    2) Cross-core Block_Self / Wakeup (blocked on Core 1, woken by Core 0)
   --    3) Elastic load-balance burst across Cores 0 .. CPU_Count - 1
   procedure Run_All (Expected_CPUs : Positive);

   --  Event codes logged via Log_Ring (Kind_Event, Seq => Event_ID, Value => Payload)
   Evt_Feather_Ran : constant Unsigned_64 := 16#10#;
   Evt_Block_Start : constant Unsigned_64 := 16#20#;
   Evt_Block_Woken : constant Unsigned_64 := 16#21#;
   Evt_Elastic_Run : constant Unsigned_64 := 16#30#;
   Evt_Test_Done   : constant Unsigned_64 := 16#FF#;
end SMP_Test;
