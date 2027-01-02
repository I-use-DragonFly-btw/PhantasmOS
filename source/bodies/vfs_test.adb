with Interfaces;
with System;
with System.Storage_Elements;
with UART;
with VFS;

package body VFS_Test is
   use Interfaces;
   use System;
   use System.Storage_Elements;
   use type VFS.Node_Kind;

   Fail_Count : Natural := 0;

   procedure Check (Cond : Boolean; Label : String) is
   begin
      if not Cond then
         Fail_Count := Fail_Count + 1;
         UART.Put_String ("[VFS] FAIL: ");
         UART.Put_String (Label);
         UART.Put_String ((1 => ASCII.LF));
      end if;
   end Check;

   procedure Report (Name : String; Before : Natural) is
   begin
      UART.Put_String ("[VFS] ");
      UART.Put_String (Name);
      if Fail_Count = Before then
         UART.Put_String (": PASS" & ASCII.LF);
      else
         UART.Put_String (": FAIL" & ASCII.LF);
      end if;
   end Report;

   function Res (WDir : Unsigned_64; P : String) return Unsigned_64 is
   begin
      return VFS.Resolve (WDir, P (P'First)'Address, Unsigned_64 (P'Length));
   end Res;

   function Mk_Dir (WDir : Unsigned_64; P : String) return Integer_64 is
   begin
      return VFS.Mkdir (WDir, P (P'First)'Address, Unsigned_64 (P'Length));
   end Mk_Dir;

   function Mk_Fil (WDir : Unsigned_64; P : String) return Integer_64 is
   begin
      return VFS.Mkfil (WDir, P (P'First)'Address, Unsigned_64 (P'Length));
   end Mk_Fil;

   function Open_Path
     (WDir  : Unsigned_64;
      P     : String;
      Flags : Unsigned_32) return Unsigned_64
   is
   begin
      return VFS.Open (WDir, P (P'First)'Address, Unsigned_64 (P'Length), Flags);
   end Open_Path;

   function Reg_VRoot (Name : String) return Unsigned_64 is
   begin
      return VFS.Register_Virtual_Root (Name (Name'First)'Address, Unsigned_64 (Name'Length));
   end Reg_VRoot;
   
   function Get_A
     (WDir      : Unsigned_64;
      P         : String;
      Out_Attrs : out VFS.Attrs_Record) return Integer_64
   is
   begin
      return VFS.Get_Attrs (WDir, P (P'First)'Address, Unsigned_64 (P'Length), Out_Attrs);
   end Get_A;

   function Set_A
     (WDir : Unsigned_64;
      P    : String;
      Mode : Unsigned_32) return Integer_64
   is
   begin
      return VFS.Set_Attrs (WDir, P (P'First)'Address, Unsigned_64 (P'Length), Mode);
   end Set_A;

   function Unlink_Path (WDir : Unsigned_64; P : String) return Integer_64 is
   begin
      return VFS.Unlink (WDir, P (P'First)'Address, Unsigned_64 (P'Length));
   end Unlink_Path;

   procedure Run is
      Root_Id : Unsigned_64;
      V1_Id   : Unsigned_64;
      VEx_Id  : Unsigned_64;
      F_Id    : Unsigned_64;
      Off     : Unsigned_64;
      N       : Integer_64;
      Attrs   : VFS.Attrs_Record;
      Before  : Natural;

      Msg     : constant String := "Hello, VFS!";
      Buf     : String (1 .. 32) := (others => ' ');
      Same    : Boolean;
      New_Mod : Unsigned_32;
   begin
      Fail_Count := 0;
      UART.Put_String ("[VFS] start" & ASCII.LF);

      Root_Id := VFS.Root_Node;

      --  1. Boot layout & D/ root
      Before := Fail_Count;
      Check (Root_Id /= VFS.Invalid_Node, "R/ exists");
      Check (Res (Root_Id, "R/") = Root_Id, "resolve R/");
      Check (Res (Root_Id, "D/") /= VFS.Invalid_Node, "resolve D/");
      Check (Res (Root_Id, "R/loader/") /= VFS.Invalid_Node, "R/loader/");
      Check (Res (Root_Id, "R/system/") /= VFS.Invalid_Node, "R/system/");
      Check (Res (Root_Id, "R/programs/base/") /= VFS.Invalid_Node, "R/programs/base/");
      Check (Res (Root_Id, "R/programs/external/") /= VFS.Invalid_Node, "R/programs/external/");
      Check (Res (Root_Id, "R/libraries/") /= VFS.Invalid_Node, "R/libraries/");
      Check (Res (Root_Id, "R/data/") /= VFS.Invalid_Node, "R/data/");
      Check (Res (Root_Id, "R/mount/") /= VFS.Invalid_Node, "R/mount/");
      Check (Res (Root_Id, "R/haven/") /= VFS.Invalid_Node, "R/haven/");
      Report ("layout", Before);

      --  2. Virtual root V* naming rules
      Before := Fail_Count;
      Check (Reg_VRoot ("V") = VFS.Invalid_Node, "reject bare V");
      Check (Reg_VRoot ("V_") = VFS.Invalid_Node, "reject bare V_");
      Check (Reg_VRoot ("Vabc") = VFS.Invalid_Node, "reject Vabc (no _)");
      Check (Reg_VRoot ("X1") = VFS.Invalid_Node, "reject non-V root");
      V1_Id := Reg_VRoot ("V1");
      VEx_Id := Reg_VRoot ("V_example");
      Check (V1_Id /= VFS.Invalid_Node, "register V1");
      Check (VEx_Id /= VFS.Invalid_Node, "register V_example");
      Check (Reg_VRoot ("V1") = VFS.Invalid_Node, "reject duplicate V1");
      Check (Res (Root_Id, "V1/") = V1_Id, "resolve V1/");
      Check (Res (Root_Id, "V_example/") = VEx_Id, "resolve V_example/");
      Report ("vroots", Before);

      --  3. Leading '/' rejection, strict trailing '/' rules, and case sensitivity
      Before := Fail_Count;
      Check (Res (Root_Id, "/R/") = VFS.Invalid_Node, "reject leading / on R/");
      Check (Res (Root_Id, "R") = VFS.Invalid_Node, "reject R without trailing /");
      Check (Res (Root_Id, "R/haven") = VFS.Invalid_Node, "reject dir without trailing /");
      Check (Res (Root_Id, "r/haven/") = VFS.Invalid_Node, "case-sensitive root r/");
      Check (Res (Root_Id, "R/Haven/") = VFS.Invalid_Node, "case-sensitive dir Haven/");
      Check (Mk_Dir (Root_Id, "R/haven/bad") = -1, "mkdir requires trailing /");
      Check (Mk_Fil (Root_Id, "R/haven/bad/") = -1, "mkfil rejects trailing /");
      Check (Mk_Dir (Root_Id, "/R/haven/bad/") = -1, "mkdir rejects leading /");
      Check (Mk_Fil (Root_Id, "/R/haven/bad") = -1, "mkfil rejects leading /");
      Report ("path-rules", Before);

      --  4. Directory/file creation, relative resolution, read/write, and EOF
      Before := Fail_Count;
      Check (Mk_Dir (Root_Id, "R/haven/boo/") = 0, "mkdir R/haven/boo/");
      Check (Mk_Dir (Root_Id, "R/haven/boo/") = -1, "reject duplicate mkdir");
      Check (Mk_Fil (Root_Id, "R/haven/boo/foo") = 0, "mkfil R/haven/boo/foo");
      Check (Res (Root_Id, "R/haven/boo/foo/") = VFS.Invalid_Node, "reject file with trailing /");
      Check (Res (Root_Id, "R/haven/boo/Foo") = VFS.Invalid_Node, "case-sensitive file Foo");
      Check (Res (Res (Root_Id, "R/haven/"), "boo/foo") /= VFS.Invalid_Node, "relative resolve");

      F_Id := Open_Path (Root_Id, "R/haven/boo/foo", VFS.Open_Read or VFS.Open_Write);
      Check (F_Id /= VFS.Invalid_Node, "open existing file");
      Check (VFS.Get_Kind (F_Id) = VFS.Node_File, "kind is Node_File");

      Off := 0;
      N := VFS.Write (F_Id, Off, Unsigned_64 (To_Integer (Msg (Msg'First)'Address)), Unsigned_64 (Msg'Length));
      Check (N = Integer_64 (Msg'Length), "write length");
      Check (VFS.File_Size (F_Id) = Unsigned_64 (Msg'Length), "file size after write");

      Off := 0;
      N := VFS.Read (F_Id, Off, Unsigned_64 (To_Integer (Buf (Buf'First)'Address)), Unsigned_64 (Buf'Length));
      Check (N = Integer_64 (Msg'Length), "read length");
      Same := True;
      for I in 1 .. Msg'Length loop
         if Buf (I) /= Msg (Msg'First + I - 1) then
            Same := False;
         end if;
      end loop;
      Check (Same, "read data matches written");

      N := VFS.Read (F_Id, Off, Unsigned_64 (To_Integer (Buf (Buf'First)'Address)), 4);
      Check (N = 0, "EOF returns 0");
      Report ("io", Before);

      --  5. 20-bit attributes (getattrs / chattrs) and unlink protections
      Before := Fail_Count;
      Check (Get_A (Root_Id, "R/haven/boo/foo", Attrs) = 0, "getattrs");
      Check (Attrs.Kind = VFS.Node_File, "attrs kind");
      Check (Attrs.Size = Unsigned_64 (Msg'Length), "attrs size");

      --  Clear owner Perm_D so unlink must fail
      New_Mod := Shift_Left (VFS.Perm_R or VFS.Perm_W or VFS.Perm_X, VFS.Shift_Owner);
      Check (Set_A (Root_Id, "R/haven/boo/foo", New_Mod) = 0, "chattrs -D");
      Check (Unlink_Path (Root_Id, "R/haven/boo/foo") = -1, "unlink blocked without D");
      Check (Unlink_Path (Root_Id, "R/") = -1, "cannot unlink root R/");
      Check (Unlink_Path (Root_Id, "R/haven/boo/") = -1, "cannot unlink non-empty dir");

      --  Restore Perm_D, unlink file, then unlink now-empty dir
      New_Mod := Shift_Left (VFS.Perm_R or VFS.Perm_W or VFS.Perm_D, VFS.Shift_Owner);
      Check (Set_A (Root_Id, "R/haven/boo/foo", New_Mod) = 0, "chattrs +D");
      Check (Unlink_Path (Root_Id, "R/haven/boo/foo") = 0, "unlink file");
      Check (Unlink_Path (Root_Id, "R/haven/boo/") = 0, "unlink empty dir");
      Check (Res (Root_Id, "R/haven/boo/") = VFS.Invalid_Node, "dir removed");
      Report ("attrs/unlink", Before);
   end Run;

end VFS_Test;
