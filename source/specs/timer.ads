package Timer is
   Timer_INTID : constant := 30; -- Non-secure physical timer PPI

   procedure Init;
   procedure Handle_Tick;
end Timer;
