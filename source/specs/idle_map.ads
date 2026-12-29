with SWKT_Types;

package Idle_Map is
   use SWKT_Types;

   procedure Init (Count : Positive);
   procedure Set_Idle (ID : CPU_ID);
   procedure Clear_Idle (ID : CPU_ID);

   function Try_Claim_Idle
     (Exclude : CPU_ID;
      Target  : out CPU_ID) return Boolean;
end Idle_Map;
