with PCB;
with SWKT;

package body Signals is
   use type System.Address;
   use type PCB.Process_State;

   function Lookup (Sig : Unsigned_32) return Signal_Desc is
   begin
      case Sig is
         when SIGKILL =>
            return (Number => 0,  Default => Act_Terminate, Catchable => False, Ignorable => False, Valid => True);
         when SIGSTOP =>
            return (Number => 1,  Default => Act_Stop,      Catchable => False, Ignorable => False, Valid => True);
         when SIGRET =>
            return (Number => 2,  Default => Act_Continue,  Catchable => False, Ignorable => False, Valid => True);
         when SIGWATCH =>
            return (Number => 3,  Default => Act_Terminate, Catchable => True,  Ignorable => True,  Valid => True);
         when SIGSTAT =>
            return (Number => 4,  Default => Act_Report,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGEXIT =>
            return (Number => 5,  Default => Act_Terminate, Catchable => True,  Ignorable => False, Valid => True);
         when SIGMEMV =>
            return (Number => 6,  Default => Act_Terminate, Catchable => True,  Ignorable => False, Valid => True);
         when SIGABRT =>
            return (Number => 7,  Default => Act_Terminate, Catchable => True,  Ignorable => False, Valid => True);
         when SIGCONS =>
            return (Number => 8,  Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGPNP =>
            return (Number => 9,  Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGINVI =>
            return (Number => 10, Default => Act_Terminate, Catchable => True,  Ignorable => False, Valid => True);
         when SIGINVFPI =>
            return (Number => 11, Default => Act_Terminate, Catchable => True,  Ignorable => False, Valid => True);
         when SIGPWR =>
            return (Number => 12, Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGSUCC =>
            return (Number => 13, Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGNI =>
            return (Number => 14, Default => Act_Terminate, Catchable => True,  Ignorable => True,  Valid => True);
         when SIGAL =>
            return (Number => 15, Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGC =>
            return (Number => 16, Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGCP =>
            return (Number => 17, Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when SIGCD =>
            return (Number => 18, Default => Act_Ignore,    Catchable => True,  Ignorable => True,  Valid => True);
         when others =>
            return (Number => 0,  Default => Act_Ignore,    Catchable => False, Ignorable => False, Valid => False);
      end case;
   end Lookup;

   function Is_Valid (Sig : Unsigned_32) return Boolean is
   begin
      return Lookup (Sig).Valid;
   end Is_Valid;

   function Is_Catchable (Sig : Unsigned_32) return Boolean is
   begin
      return Lookup (Sig).Catchable;
   end Is_Catchable;

   function Is_Ignorable (Sig : Unsigned_32) return Boolean is
   begin
      return Lookup (Sig).Ignorable;
   end Is_Ignorable;

   function Default_For (Sig : Unsigned_32) return Default_Action is
   begin
      return Lookup (Sig).Default;
   end Default_For;

   procedure Handle_Default
     (Proc_Addr : System.Address;
      Sig       : Unsigned_32;
      Value     : Unsigned_64)
   is
      pragma Unreferenced (Value);
      P : PCB.Process_Control_Block
        with Import, Address => Proc_Addr;
   begin
      if Proc_Addr = System.Null_Address then
         return;
      end if;

      case Default_For (Sig) is
         when Act_Stop =>
            P.State := PCB.Proc_Blocked;
            SWKT.Block_Self;
         when Act_Continue =>
            if P.State = PCB.Proc_Blocked then
               P.State := PCB.Proc_Runnable;
            end if;
         when Act_Report =>
            null;
         when Act_Ignore | Act_Terminate =>
            null;
      end case;
   end Handle_Default;

end Signals;
