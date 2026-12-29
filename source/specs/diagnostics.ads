with Interfaces;

package Diagnostics is
   Max_Code_Len : constant := 48;
   Max_Note_Len : constant := 180;

   subtype Event_Code is String (1 .. Max_Code_Len);
   subtype Dev_Note   is String (1 .. Max_Note_Len);

   -- Recoverable (pauses until a key is pressed)
   procedure Frown
     (Code : String;
      Arg  : Interfaces.Unsigned_64;
      Note : String := "");

   procedure Frown
     (Code : String;
      Arg  : String;
      Note : String := "");

   -- Fatal (masks interrupts and halts permanently)
   procedure Panic
     (Code : String;
      Arg  : Interfaces.Unsigned_64;
      Note : String := "")
     with No_Return;

   procedure Panic
     (Code : String;
      Arg  : String;
      Note : String := "")
     with No_Return;

   pragma No_Inline (Frown);
   pragma No_Inline (Panic);
end Diagnostics;
