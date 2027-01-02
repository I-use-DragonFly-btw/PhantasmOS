with Interfaces;
with System;

package Signals is
   use Interfaces;

   Max_Signals : constant := 32;

   --  Explicit signal numbers (0 .. 18 defined; 19 .. 31 reserved)
   SIGKILL   : constant Unsigned_32 := 0;  -- Kill immediately (uncatchable, unignorable)
   SIGSTOP   : constant Unsigned_32 := 1;  -- Stop without destroying data/descriptors
   SIGRET    : constant Unsigned_32 := 2;  -- Resume a previously stopped process
   SIGWATCH  : constant Unsigned_32 := 3;  -- Watchdog event triggered
   SIGSTAT   : constant Unsigned_32 := 4;  -- Report status of current foreground process
   SIGEXIT   : constant Unsigned_32 := 5;  -- Exit gracefully, saving state properly
   SIGMEMV   : constant Unsigned_32 := 6;  -- Memory protection / segmentation violation
   SIGABRT   : constant Unsigned_32 := 7;  -- Abort
   SIGCONS   : constant Unsigned_32 := 8;  -- Console connection event
   SIGPNP    : constant Unsigned_32 := 9;  -- Plug-and-play hardware event
   SIGINVI   : constant Unsigned_32 := 10; -- Invalid processor instruction
   SIGINVFPI : constant Unsigned_32 := 11; -- Invalid FPU instruction
   SIGPWR    : constant Unsigned_32 := 12; -- Power event (not necessarily a failure)
   SIGSUCC   : constant Unsigned_32 := 13; -- Dummy success signal
   SIGNI     : constant Unsigned_32 := 14; -- Called something not implemented
   SIGAL     : constant Unsigned_32 := 15; -- Alarm / console bell
   SIGC      : constant Unsigned_32 := 16; -- Custom / user-defined signal
   SIGCP     : constant Unsigned_32 := 17; -- Custom signal (privileged users, non-daemon)
   SIGCD     : constant Unsigned_32 := 18; -- Custom signal (daemons only)

   type Signal_Number is range 0 .. Max_Signals - 1;

   --  Default disposition when Sig_Handlers(Sig) = 0
   type Default_Action is
     (Act_Ignore,     -- Drop silently
      Act_Terminate,  -- Set Zombie and exit task
      Act_Stop,       -- Suspend process (keep state & descriptors)
      Act_Continue,   -- Resume a stopped process
      Act_Report);    -- Status / notification hook

   type Signal_Desc is record
      Number    : Signal_Number  := 0;
      Default   : Default_Action := Act_Terminate;
      Catchable : Boolean        := True;
      Ignorable : Boolean        := True;
      Valid     : Boolean        := False;
   end record;

   function Lookup (Sig : Unsigned_32) return Signal_Desc;

   function Is_Valid     (Sig : Unsigned_32) return Boolean;
   function Is_Catchable (Sig : Unsigned_32) return Boolean;
   function Is_Ignorable (Sig : Unsigned_32) return Boolean;
   function Default_For  (Sig : Unsigned_32) return Default_Action;

   --  Hook for kernel-side default actions (stop/continue/status)
   procedure Handle_Default
     (Proc_Addr : System.Address;
      Sig       : Unsigned_32;
      Value     : Unsigned_64);

end Signals;
