with Interfaces;
with System;
with System.Storage_Elements;
with UART;
with VFS;

package body Shell_Boot is
   use Interfaces;
   use System;
   use System.Storage_Elements;
   use type System.Address;

   Userprogs_Start : Character
     with Import,
          Convention    => C,
          External_Name => "__userprogs_start";

   Userprogs_End : Character
     with Import,
          Convention    => C,
          External_Name => "__userprogs_end";

   type Userprog_Entry is record
      Path_Addr  : System.Address; -- +0x00
      Start_Addr : System.Address; -- +0x08
      End_Addr   : System.Address; -- +0x10
   end record
     with Convention => C,
          Size       => 24 * 8;

   Entry_Size : constant Unsigned_64 := 24;

   function Read_CString
     (Addr    : System.Address;
      Buf     : out String;
      Out_Len : out Natural) return Boolean
   is
      Base : constant Unsigned_64 := Unsigned_64 (To_Integer (Addr));
      F    : constant Positive := Buf'First;
   begin
      Out_Len := 0;
      if Addr = System.Null_Address then
         return False;
      end if;

      for I in 0 .. Buf'Length loop
         declare
            B : Unsigned_8
              with Import,
                   Address => To_Address (Integer_Address (Base + Unsigned_64 (I)));
         begin
            if B = 0 then
               return Out_Len > 0;
            end if;
            if I = Buf'Length then
               return False;
            end if;
            Buf (F + I) := Character'Val (Natural (B));
            Out_Len := Out_Len + 1;
         end;
      end loop;

      return False;
   end Read_CString;

   function Install_Image
     (Path       : String;
      Start_Addr : System.Address;
      End_Addr   : System.Address) return Boolean
   is
      Root_Id  : constant Unsigned_64 := VFS.Root_Node;
      Start_VA : constant Unsigned_64 := Unsigned_64 (To_Integer (Start_Addr));
      End_VA   : constant Unsigned_64 := Unsigned_64 (To_Integer (End_Addr));
      Len      : Unsigned_64;
      Node_Id  : Unsigned_64;
      Off      : Unsigned_64 := 0;
      Written  : Integer_64;
   begin
      if Root_Id = VFS.Invalid_Node
        or else Path'Length = 0
        or else End_VA <= Start_VA
      then
         UART.Put_String ("[SHELL] install failed: invalid bounds" & ASCII.LF);
         return False;
      end if;

      Len := End_VA - Start_VA;
      if Len > Unsigned_64 (VFS.Max_File_Bytes) then
         UART.Put_String ("[SHELL] install failed: size ");
         UART.Put_Hex (Len);
         UART.Put_Char (ASCII.LF);
         return False;
      end if;

      Node_Id := VFS.Open
        (Root_Id,
         Path (Path'First)'Address,
         Unsigned_64 (Path'Length),
         VFS.Open_Create or VFS.Open_Write or VFS.Open_Trunc);
      if Node_Id = VFS.Invalid_Node then
         UART.Put_String ("[SHELL] install failed: open" & ASCII.LF);
         return False;
      end if;

      while Off < Len loop
         Written := VFS.Write (Node_Id, Off, Start_VA + Off, Len - Off);
         if Written <= 0 then
            UART.Put_String ("[SHELL] install failed: write" & ASCII.LF);
            return False;
         end if;
      end loop;

      if VFS.Set_Attrs
           (Root_Id,
            Path (Path'First)'Address,
            Unsigned_64 (Path'Length),
            VFS.Default_Exec_Mode) /= 0
      then
         UART.Put_String ("[SHELL] install failed: chattrs" & ASCII.LF);
         return False;
      end if;

      UART.Put_String ("[SHELL] installed ");
      UART.Put_String (Path);
      UART.Put_String (" (");
      UART.Put_Hex (Len);
      UART.Put_String (" bytes)" & ASCII.LF);
      return True;
   end Install_Image;

   function Install return Boolean is
      Table_Start : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (Userprogs_Start'Address));
      Table_End   : constant Unsigned_64 :=
        Unsigned_64 (To_Integer (Userprogs_End'Address));
      Off         : Unsigned_64 := 0;
      Count       : Unsigned_64 := 0;
      Ok          : Boolean := True;
   begin
      if Table_End < Table_Start
        or else ((Table_End - Table_Start) mod Entry_Size) /= 0
      then
         UART.Put_String ("[SHELL] install failed: corrupt userprog table" & ASCII.LF);
         return False;
      end if;

      while Off + Entry_Size <= Table_End - Table_Start loop
         declare
            Ent : Userprog_Entry
              with Import,
                   Address => To_Address (Integer_Address (Table_Start + Off));
            Path_Buf : String (1 .. VFS.Max_Path_Len);
            Path_Len : Natural;
         begin
            if Read_CString (Ent.Path_Addr, Path_Buf, Path_Len) then
               if Install_Image
                    (Path_Buf (1 .. Path_Len), Ent.Start_Addr, Ent.End_Addr)
               then
                  Count := Count + 1;
               else
                  Ok := False;
               end if;
            else
               UART.Put_String ("[SHELL] install failed: bad manifest path" & ASCII.LF);
               Ok := False;
            end if;
         end;

         Off := Off + Entry_Size;
      end loop;

      UART.Put_String ("[SHELL] total installed: ");
      UART.Put_Hex (Count);
      UART.Put_Char (ASCII.LF);
      return Ok;
   end Install;
end Shell_Boot;
