with SWKT_Types;

package MPSC_Inbox is
   use SWKT_Types;

   --  Allocates 0 bytes when Count = 1; O(N) bounded MPSC inbox per CPU otherwise.
   procedure Init (Count : Positive);
   
   type Msg_Kind is (Op_Feather, Op_Wake, Op_Free);

   function Has_Space (Dst : CPU_ID) return Boolean;
   function Push (Dst : CPU_ID; Msg : IPI_Message) return Boolean;
   function Pop (Dst : CPU_ID; Msg : out IPI_Message) return Boolean;
end MPSC_Inbox;
