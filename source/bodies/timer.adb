with Interfaces;
with System.Machine_Code;
with UART;

package body Timer is
   use Interfaces;
   use System.Machine_Code;

   Timer_Freq : Unsigned_64 := 0;
   Tick_Count : Unsigned_64 := 0;

   procedure Init is
   begin
      Asm ("mrs %0, cntfrq_el0",
           Outputs  => Unsigned_64'Asm_Output ("=r", Timer_Freq),
           Volatile => True);

      Asm ("msr cntp_tval_el0, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Timer_Freq),
           Volatile => True);

      Asm ("msr cntp_ctl_el0, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", 1),
           Volatile => True);
   end Init;

   procedure Handle_Tick is
   begin
      Tick_Count := Tick_Count + 1;
      UART.Put_String ("Tick #");
      UART.Put_Hex (Tick_Count);
      UART.Put_Char (ASCII.LF);

      Asm ("msr cntp_tval_el0, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Timer_Freq),
           Volatile => True);
   end Handle_Tick;
end Timer;
