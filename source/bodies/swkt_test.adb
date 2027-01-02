with Interfaces;
with System;
with SWKT;
with SWKT_Types;
with UART;

package body SWKT_Test is
   use Interfaces;
   use SWKT_Types;
   use type System.Address;

   procedure Feather_Job (Arg : Unsigned_64)
     with Convention => C;

   procedure Light_Worker (Arg : Unsigned_64)
     with Convention => C;

   procedure Elastic_Worker (Arg : Unsigned_64)
     with Convention => C;

   procedure Feather_Job (Arg : Unsigned_64) is
   begin
      UART.Put_String ("SWKT feather   : ");
      UART.Put_Hex (Arg);
      UART.Put_Char (ASCII.LF);
   end Feather_Job;

   procedure Light_Worker (Arg : Unsigned_64) is
   begin
      UART.Put_String ("Light start    : ");
      UART.Put_Hex (Arg);
      UART.Put_Char (ASCII.LF);

      SWKT.Yield;

      UART.Put_String ("Light done     : ");
      UART.Put_Hex (Arg);
      UART.Put_Char (ASCII.LF);
   end Light_Worker;

   procedure Elastic_Worker (Arg : Unsigned_64) is
   begin
      UART.Put_String ("Elastic start  : ");
      UART.Put_Hex (Arg);
      UART.Put_Char (ASCII.LF);

      SWKT.Yield;

      UART.Put_String ("Elastic done   : ");
      UART.Put_Hex (Arg);
      UART.Put_Char (ASCII.LF);
   end Elastic_Worker;

   procedure Run is
      Ok : Boolean;
      T1 : Task_Handle;
      T2 : Task_Handle;
      T3 : Task_Handle;
   begin
      --  Queue all test work before dispatching the first switch
      SWKT.Crit_Enter;

      Ok := SWKT.Post_Feather_Local (Feather_Job'Address, 16#F00D#);
      if not Ok then
         UART.Put_String ("SWKT feather post failed" & ASCII.LF);
      end if;

      T1 := SWKT.Spawn (Light_Worker'Address, 1, Tier => Tier_Light);
      T2 := SWKT.Spawn (Light_Worker'Address, 2, Tier => Tier_Light);
      T3 := SWKT.Spawn (Elastic_Worker'Address, 3, Tier => Tier_Elastic);

      if T1 = Null_Task or else T2 = Null_Task or else T3 = Null_Task then
         UART.Put_String ("SWKT spawn failed" & ASCII.LF);
      end if;

      SWKT.Crit_Exit;
   end Run;
end SWKT_Test;
