with Interfaces;
with Log_Ring;
with Per_CPU;
with SWKT;
with SWKT_Atomics;

package body SMP_Test is
   use Interfaces;

   Max_Test_CPUs : constant := 8;

   --  Per-CPU completion flags (cache-line padded, zero lock / zero race)
   type Hit_Slot is record
      Flag : Unsigned_64;
      Pad  : Unsigned_64;
   end record
     with Alignment => 64;

   Feather_Hits : array (0 .. Max_Test_CPUs - 1) of Hit_Slot;

   procedure Feather_Ping (Arg : Unsigned_64) is
      Me : constant Natural := Natural (Per_CPU.My_CPU_ID);
   begin
      Log_Ring.Push
        (Log_Ring.Kind_Event,
         Evt_Feather_Ran,
         Unsigned_64 (Me) * 16#100# + Arg);

      if Me < Max_Test_CPUs then
         SWKT_Atomics.DSB_ISH;
         Feather_Hits (Me).Flag := 1;
         SWKT_Atomics.DSB_ISH;
      end if;
   end Feather_Ping;

   function All_Feathers_Seen (Expected_CPUs : Positive) return Boolean is
   begin
      for ID in 1 .. Expected_CPUs - 1 loop
         if Feather_Hits (ID).Flag = 0 then
            return False;
         end if;
      end loop;
      return True;
   end All_Feathers_Seen;

   procedure Run_All (Expected_CPUs : Positive) is
   begin
      if Per_CPU.My_CPU_ID /= 0 then
         return;
      end if;

      for C in 0 .. Max_Test_CPUs - 1 loop
         Feather_Hits (C).Flag := 0;
      end loop;
      SWKT_Atomics.DSB_ISH;

      --  Wait until all secondary cores have registered in Per_CPU
      while Per_CPU.Online_CPU_Count < Unsigned_32 (Expected_CPUs) loop
         SWKT_Atomics.DSB_ISH;
      end loop;

      --  1) SGI doorbell + MPSC_Inbox: push a Feather continuation to Cores 1..N-1
      for ID in 1 .. Expected_CPUs - 1 loop
         if not SWKT.Post_Feather_On
           (CPU_ID (ID), Feather_Ping'Address, Unsigned_64 (ID))
         then
            Log_Ring.Push (Log_Ring.Kind_Event, 16#EE#, Unsigned_64 (ID));
         end if;
      end loop;
      
      while not All_Feathers_Seen (Expected_CPUs) loop
         Log_Ring.Drain_To_UART (16);
      end loop;

      Log_Ring.Push (Log_Ring.Kind_Event, Evt_Test_Done, Unsigned_64 (Expected_CPUs));
      Log_Ring.Drain_To_UART (32);
   end Run_All;
end SMP_Test;
