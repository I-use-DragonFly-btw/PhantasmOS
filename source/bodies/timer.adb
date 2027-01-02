with Interfaces;
with System.Machine_Code;
with Log_Ring;
with Per_CPU;
with SWKT;
with SWKT_Types;
with UART;

package body Timer is
   use Interfaces;
   use System.Machine_Code;
   use SWKT_Types;

   Max_CPUs : constant := 8;

   type Per_CPU_Counter is record
      Ticks : Unsigned_64;
      Pad   : Unsigned_64;
   end record
     with Alignment => 64;

   Timer_Freq  : Unsigned_64 := 0;
   Tick_Counts : array (0 .. Max_CPUs - 1) of Per_CPU_Counter;

   procedure Init is
      CPUs   : constant Unsigned_64 :=
        (if SWKT.CPU_Count > 0 then Unsigned_64 (SWKT.CPU_Count) else 1);
      CPU_ID : constant Natural := Natural (Per_CPU.My_CPU_ID);
      CPU    : constant Unsigned_64 := Unsigned_64 (CPU_ID) rem CPUs;
      Offset : Unsigned_64;
   begin
      if CPU_ID < Max_CPUs then
         Tick_Counts (CPU_ID).Ticks := 0;
      end if;

      Asm ("mrs %0, cntfrq_el0",
           Outputs  => Unsigned_64'Asm_Output ("=r", Timer_Freq),
           Volatile => True);

      if Timer_Freq = 0 then
         Timer_Freq := 16#03B9_ACA0#; --  fallback if cntfrq_el0 is unpopulated
      end if;

      --  Stagger initial firing across cores so IRQs do not land on the same tick.
      Offset := (Timer_Freq * CPU) / CPUs;
      if Offset = 0 then
         Offset := Timer_Freq;
      end if;

      Asm ("msr cntp_tval_el0, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Offset),
           Volatile => True);

      Asm ("msr cntp_ctl_el0, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", 1),
           Volatile => True);
   end Init;

   procedure Handle_Tick is
      CPU_ID   : constant Natural := Natural (Per_CPU.My_CPU_ID);
      New_Tick : Unsigned_64 := 0;
   begin
      if CPU_ID < Max_CPUs then
         Tick_Counts (CPU_ID).Ticks := Tick_Counts (CPU_ID).Ticks + 1;
         New_Tick := Tick_Counts (CPU_ID).Ticks;
      end if;

      if CPU_ID = 0 then
         UART.Put_String ("Tick #");
         UART.Put_Hex (New_Tick);
         UART.Put_Char (ASCII.LF);
         Log_Ring.Drain_To_UART (16);
      else
         Log_Ring.Push (Log_Ring.Kind_Tick, New_Tick, Unsigned_64 (CPU_ID));
      end if;

      Asm ("msr cntp_tval_el0, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Timer_Freq),
           Volatile => True);
   end Handle_Tick;
end Timer;
