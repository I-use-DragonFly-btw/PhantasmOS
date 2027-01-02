with System;
with System.Machine_Code;
with System.Storage_Elements;
with SWKT_Atomics;

package body VFS is
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;
   use Interfaces;

   subtype Name_Buf is String (1 .. Max_Name_Len);
   type File_Data_Array is array (0 .. Max_File_Bytes - 1) of Unsigned_8;

   --  No default field expressions so GNAT emits zero elaboration code;
   --  VFS.Init initializes every slot before use.
   type VFS_Node is record
      Kind     : Node_Kind;
      Mode     : Unsigned_32;
      Parent   : Unsigned_64; -- 0 for top-level roots (R/, D/, V*, DEV, top-level FS)
      Owner    : Unsigned_32;
      Group    : Unsigned_32;
      FS_Kind  : Unsigned_32;
      FS_Flags : Unsigned_32;
      Size     : Unsigned_64;
      Name_Len : Natural;
      Name     : Name_Buf;
      Data     : File_Data_Array;
   end record;

   type Node_Pool_Array is array (1 .. Max_Nodes) of VFS_Node;

   Nodes     : Node_Pool_Array;
   R_Root_Id : Unsigned_64 := Invalid_Node;
   D_Root_Id : Unsigned_64 := Invalid_Node;
   VFS_Lock  : aliased Unsigned_32 := 0;
   Inited    : Boolean := False;

   procedure Lock_VFS is
      Val, Status : Unsigned_32;
   begin
      Asm (Template =>
             "1: ldaxr %w0, [%2]" & ASCII.LF &
             "   cbnz  %w0, 2f" & ASCII.LF &
             "   mov   %w0, #1" & ASCII.LF &
             "   stlxr %w1, %w0, [%2]" & ASCII.LF &
             "   cbnz  %w1, 1b" & ASCII.LF &
             "   b     3f" & ASCII.LF &
             "2: wfe" & ASCII.LF &
             "   b     1b" & ASCII.LF &
             "3:",
           Outputs  =>
             (Unsigned_32'Asm_Output ("=&r", Val),
              Unsigned_32'Asm_Output ("=&r", Status)),
           Inputs   => System.Address'Asm_Input ("r", VFS_Lock'Address),
           Clobber  => "cc,memory",
           Volatile => True);
   end Lock_VFS;

   procedure Unlock_VFS is
   begin
      SWKT_Atomics.Store_Release_U32 (VFS_Lock'Address, 0);
      Asm (Template => "sev", Volatile => True);
   end Unlock_VFS;

   function Read_Byte (Base : System.Address; Off : Unsigned_64) return Character is
      B : Unsigned_8
        with Import,
             Address => To_Address (Integer_Address (To_Integer (Base)) + Integer_Address (Off));
   begin
      return Character'Val (Natural (B));
   end Read_Byte;

   procedure Write_Byte (Addr : Unsigned_64; C : Character) is
      Dst : Unsigned_8
        with Import, Address => To_Address (Integer_Address (Addr));
   begin
      Dst := Unsigned_8 (Character'Pos (C));
   end Write_Byte;

   function Is_Digit (C : Character) return Boolean is
   begin
      return C in '0' .. '9';
   end Is_Digit;

   function Is_Ident_Char (C : Character) return Boolean is
   begin
      return C in '0' .. '9' or else C in 'A' .. 'Z' or else C in 'a' .. 'z' or else C = '_';
   end Is_Ident_Char;

   --  V* root rule: "V" followed by either digits (e.g. V1) or "_" + label (e.g. V_example)
   function Is_Valid_Virtual_Root (Name : String; Len : Natural) return Boolean is
      F : constant Positive := Name'First;
   begin
      if Len < 2 or else Len > Max_Name_Len or else Name (F) /= 'V' then
         return False;
      end if;

      if Is_Digit (Name (F + 1)) then
         for I in 2 .. Len loop
            if not Is_Digit (Name (F + I - 1)) then
               return False;
            end if;
         end loop;
         return True;
      elsif Name (F + 1) = '_' then
         if Len < 3 then
            return False;
         end if;
         for I in 3 .. Len loop
            if not Is_Ident_Char (Name (F + I - 1)) then
               return False;
            end if;
         end loop;
         return True;
      end if;

      return False;
   end Is_Valid_Virtual_Root;

   --  PFS device label rule: >= 2 uppercase letters followed by >= 1 digits
   --  (e.g. SATA1, IDE0, NVME0, USB2). Rejects single-letter prefixes such as V1/R1.
   function Is_Valid_Physical_Dev (Name : String; Len : Natural) return Boolean is
      F         : constant Positive := Name'First;
      I         : Natural := 1;
      Alpha_Cnt : Natural := 0;
      Digit_Cnt : Natural := 0;
   begin
      if Len < 3 or else Len > Max_Name_Len then
         return False;
      end if;

      while I <= Len and then Name (F + I - 1) in 'A' .. 'Z' loop
         Alpha_Cnt := Alpha_Cnt + 1;
         I := I + 1;
      end loop;

      while I <= Len and then Is_Digit (Name (F + I - 1)) loop
         Digit_Cnt := Digit_Cnt + 1;
         I := I + 1;
      end loop;

      return I > Len and then Alpha_Cnt >= 2 and then Digit_Cnt >= 1;
   end Is_Valid_Physical_Dev;

   function Is_Valid_Part_Num (Name : String; Len : Natural) return Boolean is
      F : constant Positive := Name'First;
   begin
      if Len = 0 or else Len > Max_Name_Len then
         return False;
      end if;

      for I in 1 .. Len loop
         if not Is_Digit (Name (F + I - 1)) then
            return False;
         end if;
      end loop;

      return True;
   end Is_Valid_Part_Num;

   function Name_Matches (N : VFS_Node; Seg : String; Seg_Len : Natural) return Boolean is
      F : constant Positive := Seg'First;
   begin
      if N.Name_Len /= Seg_Len then
         return False;
      end if;
      for I in 1 .. Seg_Len loop
         if N.Name (I) /= Seg (F + I - 1) then
            return False;
         end if;
      end loop;
      return True;
   end Name_Matches;

   procedure Set_Node_Name (N : in out VFS_Node; Seg : String; Seg_Len : Natural) is
      F : constant Positive := Seg'First;
   begin
      N.Name_Len := Seg_Len;
      for I in 1 .. Seg_Len loop
         N.Name (I) := Seg (F + I - 1);
      end loop;
   end Set_Node_Name;

   function Valid_Id (Id : Unsigned_64) return Boolean is
   begin
      return Id >= 1 and then Id <= Unsigned_64 (Max_Nodes);
   end Valid_Id;

   procedure Clear_Node_Locked (Id : Unsigned_64) is
   begin
      Nodes (Natural (Id)).Kind     := Node_Unused;
      Nodes (Natural (Id)).Mode     := 0;
      Nodes (Natural (Id)).Parent   := 0;
      Nodes (Natural (Id)).Owner    := 0;
      Nodes (Natural (Id)).Group    := 0;
      Nodes (Natural (Id)).FS_Kind  := FS_None;
      Nodes (Natural (Id)).FS_Flags := 0;
      Nodes (Natural (Id)).Size     := 0;
      Nodes (Natural (Id)).Name_Len := 0;
   end Clear_Node_Locked;

   function Alloc_Node_Locked
     (Kind    : Node_Kind;
      Parent  : Unsigned_64;
      Seg     : String;
      Seg_Len : Natural;
      Mode    : Unsigned_32) return Unsigned_64
   is
   begin
      if Seg_Len = 0 or else Seg_Len > Max_Name_Len then
         return Invalid_Node;
      end if;

      for I in Nodes'Range loop
         if Nodes (I).Kind = Node_Unused then
            Nodes (I).Kind     := Kind;
            Nodes (I).Mode     := Mode;
            Nodes (I).Parent   := Parent;
            Nodes (I).Owner    := 0;
            Nodes (I).Group    := 0;
            Nodes (I).FS_Kind  := FS_None;
            Nodes (I).FS_Flags := 0;
            Nodes (I).Size     := 0;
            Set_Node_Name (Nodes (I), Seg, Seg_Len);
            return Unsigned_64 (I);
         end if;
      end loop;

      return Invalid_Node;
   end Alloc_Node_Locked;

   function Find_Child_Locked
     (Parent_Id : Unsigned_64;
      Seg       : String;
      Seg_Len   : Natural;
      Want_Dir  : Boolean) return Unsigned_64
   is
   begin
      for I in Nodes'Range loop
         if Nodes (I).Kind /= Node_Unused
           and then (Nodes (I).Kind = Node_Dir) = Want_Dir
           and then Nodes (I).Parent = Parent_Id
           and then Name_Matches (Nodes (I), Seg, Seg_Len)
         then
            return Unsigned_64 (I);
         end if;
      end loop;
      return Invalid_Node;
   end Find_Child_Locked;

   --  Walks up Parent links to enforce FS_Flag_ReadOnly across an entire subtree
   function Is_Read_Only_Locked (Node_Id : Unsigned_64) return Boolean is
      Cur   : Unsigned_64 := Node_Id;
      Steps : Natural := 0;
   begin
      while Valid_Id (Cur) and then Steps < Max_Nodes loop
         if (Nodes (Natural (Cur)).FS_Flags and FS_Flag_ReadOnly) /= 0 then
            return True;
         end if;
         Cur   := Nodes (Natural (Cur)).Parent;
         Steps := Steps + 1;
      end loop;
      return False;
   end Is_Read_Only_Locked;

   --  Returns True if Seg is a registered top-level root (R, D, V*, device, or FS root)
   function Is_Root_Segment (Seg : String; Seg_Len : Natural) return Boolean is
      F : constant Positive := Seg'First;
   begin
      if Seg_Len = 1 and then (Seg (F) = 'R' or else Seg (F) = 'D') then
         return True;
      end if;
      if Is_Valid_Virtual_Root (Seg, Seg_Len) then
         return True;
      end if;
      if Find_Child_Locked (0, Seg, Seg_Len, Want_Dir => True) /= Invalid_Node then
         return True;
      end if;
      return False;
   end Is_Root_Segment;

   function Copy_Path
     (Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Out_Path  : out String;
      Out_Len   : out Natural) return Boolean
   is
      F : constant Positive := Out_Path'First;
   begin
      Out_Len := 0;
      if Path_Addr = System.Null_Address
        or else Path_Len = 0
        or else Path_Len > Unsigned_64 (Max_Path_Len)
      then
         return False;
      end if;

      Out_Len := Natural (Path_Len);
      for I in 1 .. Out_Len loop
         Out_Path (F + I - 1) := Read_Byte (Path_Addr, Unsigned_64 (I - 1));
      end loop;

      --  Leading '/' is strictly rejected
      if Out_Path (F) = '/' then
         return False;
      end if;

      return True;
   end Copy_Path;

   --  Extract next '/' delimited segment starting at Pos.
   --  Returns False on empty segment ("//").
   function Next_Segment
     (Path    : String;
      Len     : Natural;
      Pos     : in out Natural;
      Seg     : out Name_Buf;
      Seg_Len : out Natural) return Boolean
   is
      F       : constant Positive := Path'First;
      Start_P : constant Natural := Pos;
   begin
      Seg_Len := 0;
      if Pos > Len then
         return False;
      end if;

      while Pos <= Len and then Path (F + Pos - 1) /= '/' loop
         if Seg_Len >= Max_Name_Len then
            return False;
         end if;
         Seg_Len := Seg_Len + 1;
         Seg (Seg_Len) := Path (F + Pos - 1);
         Pos := Pos + 1;
      end loop;

      if Pos = Start_P then
         return False; -- Empty segment ("//")
      end if;

      if Pos <= Len and then Path (F + Pos - 1) = '/' then
         Pos := Pos + 1;
      end if;

      return True;
   end Next_Segment;

   function Resolve_Locked
     (WDir_Id : Unsigned_64;
      Path    : String;
      Len     : Natural) return Unsigned_64
   is
      F                  : constant Positive := Path'First;
      Has_Trailing_Slash : constant Boolean := (Path (F + Len - 1) = '/');
      Pos                : Natural := 1;
      Cur                : Unsigned_64;
      Seg                : Name_Buf;
      Seg_Len            : Natural;
   begin
      if not Next_Segment (Path, Len, Pos, Seg, Seg_Len) then
         return Invalid_Node;
      end if;

      if Is_Root_Segment (Seg, Seg_Len) then
         Cur := Find_Child_Locked
           (0, Seg, Seg_Len, Want_Dir => (Pos <= Len) or else Has_Trailing_Slash);
         if Cur = Invalid_Node then
            return Invalid_Node;
         end if;
      else
         if not Valid_Id (WDir_Id) or else Nodes (Natural (WDir_Id)).Kind /= Node_Dir then
            return Invalid_Node;
         end if;
         Cur := Find_Child_Locked
           (WDir_Id, Seg, Seg_Len, Want_Dir => (Pos <= Len) or else Has_Trailing_Slash);
         if Cur = Invalid_Node then
            return Invalid_Node;
         end if;
      end if;

      while Pos <= Len loop
         if Nodes (Natural (Cur)).Kind /= Node_Dir then
            return Invalid_Node;
         end if;

         if not Next_Segment (Path, Len, Pos, Seg, Seg_Len) then
            return Invalid_Node;
         end if;

         Cur := Find_Child_Locked
           (Cur, Seg, Seg_Len, Want_Dir => (Pos <= Len) or else Has_Trailing_Slash);
         if Cur = Invalid_Node then
            return Invalid_Node;
         end if;
      end loop;

      --  Strict directory/file trailing-slash rule:
      --  Trailing '/' => MUST be a directory; no trailing '/' => MUST NOT be a directory.
      if Has_Trailing_Slash then
         if Nodes (Natural (Cur)).Kind /= Node_Dir then
            return Invalid_Node;
         end if;
      else
         if Nodes (Natural (Cur)).Kind = Node_Dir then
            return Invalid_Node;
         end if;
      end if;

      return Cur;
   end Resolve_Locked;

   --  Resolve parent directory and final leaf name for Mkdir / Mkfil / Open(Create) / Register_FS
   function Resolve_Parent_Locked
     (WDir_Id   : Unsigned_64;
      Path      : String;
      Len       : Natural;
      Parent_Id : out Unsigned_64;
      Leaf      : out Name_Buf;
      Leaf_Len  : out Natural) return Boolean
   is
      Pos     : Natural := 1;
      Cur     : Unsigned_64 := Invalid_Node;
      Seg     : Name_Buf;
      Seg_Len : Natural;
      First   : Boolean := True;
   begin
      Parent_Id := Invalid_Node;
      Leaf_Len  := 0;

      while Pos <= Len loop
         if not Next_Segment (Path, Len, Pos, Seg, Seg_Len) then
            return False;
         end if;

         if Pos > Len then
            --  Final segment = leaf name
            if First then
               if not Valid_Id (WDir_Id) or else Nodes (Natural (WDir_Id)).Kind /= Node_Dir then
                  return False;
               end if;
               Parent_Id := WDir_Id;
            else
               if not Valid_Id (Cur) or else Nodes (Natural (Cur)).Kind /= Node_Dir then
                  return False;
               end if;
               Parent_Id := Cur;
            end if;
            Leaf_Len := Seg_Len;
            for I in 1 .. Seg_Len loop
               Leaf (I) := Seg (I);
            end loop;
            return True;
         end if;

         if First then
            if Is_Root_Segment (Seg, Seg_Len) then
               Cur := Find_Child_Locked (0, Seg, Seg_Len, Want_Dir => True);
            else
               if not Valid_Id (WDir_Id) or else Nodes (Natural (WDir_Id)).Kind /= Node_Dir then
                  return False;
               end if;
               Cur := Find_Child_Locked (WDir_Id, Seg, Seg_Len, Want_Dir => True);
            end if;
            First := False;
         else
            Cur := Find_Child_Locked (Cur, Seg, Seg_Len, Want_Dir => True);
         end if;

         if Cur = Invalid_Node or else Nodes (Natural (Cur)).Kind /= Node_Dir then
            return False;
         end if;
      end loop;

      return False;
   end Resolve_Parent_Locked;

   procedure Make_Boot_Dir (Parent_Id : Unsigned_64; Name : String) is
      Unused : Unsigned_64;
      pragma Unreferenced (Unused);
      Buf    : Name_Buf;
   begin
      for I in 1 .. Name'Length loop
         Buf (I) := Name (Name'First + I - 1);
      end loop;
      Unused := Alloc_Node_Locked (Node_Dir, Parent_Id, Buf, Name'Length, Default_Dir_Mode);
   end Make_Boot_Dir;

   procedure Init is
      Progs_Id : Unsigned_64;
      Buf      : Name_Buf;
   begin
      if Inited then
         return;
      end if;

      Lock_VFS;
      for I in Nodes'Range loop
         Clear_Node_Locked (Unsigned_64 (I));
      end loop;

      --  Top-level roots: R/ (system root) and D/ (virtual devices)
      Buf (1) := 'R';
      R_Root_Id := Alloc_Node_Locked (Node_Dir, 0, Buf, 1, Default_Dir_Mode);
      if R_Root_Id /= Invalid_Node then
         Nodes (Natural (R_Root_Id)).FS_Kind := FS_Ram;
      end if;

      Buf (1) := 'D';
      D_Root_Id := Alloc_Node_Locked (Node_Dir, 0, Buf, 1, Default_Dir_Mode);
      if D_Root_Id /= Invalid_Node then
         Nodes (Natural (D_Root_Id)).FS_Kind := FS_Virtual;
      end if;

      --  Pre-populate R/ hierarchy
      Make_Boot_Dir (R_Root_Id, "loader");
      Make_Boot_Dir (R_Root_Id, "system");
      Buf (1 .. 8) := "programs";
      Progs_Id := Alloc_Node_Locked (Node_Dir, R_Root_Id, Buf, 8, Default_Dir_Mode);
      Make_Boot_Dir (Progs_Id, "base");
      Make_Boot_Dir (Progs_Id, "external");
      Make_Boot_Dir (R_Root_Id, "libraries");
      Make_Boot_Dir (R_Root_Id, "data");
      Make_Boot_Dir (R_Root_Id, "mount");
      Make_Boot_Dir (R_Root_Id, "haven");

      Inited := True;
      Unlock_VFS;
   end Init;

   function Register_Virtual_Root
     (Name_Addr : System.Address;
      Name_Len  : Unsigned_64;
      Mode      : Unsigned_32 := Default_Dir_Mode) return Unsigned_64
   is
      Buf : Name_Buf;
      Len : Natural;
      Res : Unsigned_64;
   begin
      if Name_Addr = System.Null_Address
        or else Name_Len < 2
        or else Name_Len > Unsigned_64 (Max_Name_Len)
      then
         return Invalid_Node;
      end if;

      Len := Natural (Name_Len);
      for I in 1 .. Len loop
         Buf (I) := Read_Byte (Name_Addr, Unsigned_64 (I - 1));
      end loop;

      if not Is_Valid_Virtual_Root (Buf, Len) then
         return Invalid_Node;
      end if;

      Lock_VFS;
      if Find_Child_Locked (0, Buf, Len, Want_Dir => True) /= Invalid_Node then
         Unlock_VFS;
         return Invalid_Node;
      end if;
      Res := Alloc_Node_Locked (Node_Dir, 0, Buf, Len, Mode and 16#000F_FFFF#);
      if Res /= Invalid_Node then
         Nodes (Natural (Res)).FS_Kind  := FS_Virtual;
         Nodes (Natural (Res)).FS_Flags := 0;
      end if;
      Unlock_VFS;
      return Res;
   end Register_Virtual_Root;

   function Register_FS
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      FS_Kind   : Unsigned_32;
      Mode      : Unsigned_32 := Default_Dir_Mode;
      Flags     : Unsigned_32 := 0) return Unsigned_64
   is
      Path           : String (1 .. Max_Path_Len);
      Len            : Natural;
      Pos            : Natural := 1;
      Seg1           : Name_Buf;
      Seg1_Len       : Natural;
      Seg2           : Name_Buf;
      Seg2_Len       : Natural;
      Parent_Id      : Unsigned_64;
      Dev_Id         : Unsigned_64;
      Created_Dev    : Boolean := False;
      Leaf           : Name_Buf;
      Leaf_Len       : Natural;
      Effective_Mode : constant Unsigned_32 :=
        (if Mode = 0 then Default_Dir_Mode else (Mode and 16#000F_FFFF#));
      Res            : Unsigned_64 := Invalid_Node;
   begin
      if FS_Kind /= FS_Virtual
        and then FS_Kind /= FS_Physical
        and then FS_Kind /= FS_Ram
        and then FS_Kind /= FS_Custom
      then
         return Invalid_Node;
      end if;

      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return Invalid_Node;
      end if;

      --  Registered FS roots/mounts MUST end with '/'
      if Path (Len) /= '/' then
         return Invalid_Node;
      end if;

      if not Next_Segment (Path, Len, Pos, Seg1, Seg1_Len) then
         return Invalid_Node;
      end if;

      Lock_VFS;

      if FS_Kind = FS_Virtual then
         if Pos > Len
           and then Is_Valid_Virtual_Root (Seg1, Seg1_Len)
           and then Find_Child_Locked (0, Seg1, Seg1_Len, Want_Dir => True) = Invalid_Node
         then
            Res := Alloc_Node_Locked (Node_Dir, 0, Seg1, Seg1_Len, Effective_Mode);
            if Res /= Invalid_Node then
               Nodes (Natural (Res)).FS_Kind  := FS_Virtual;
               Nodes (Natural (Res)).FS_Flags := Flags;
            end if;
         end if;

      elsif FS_Kind = FS_Physical then
         if Is_Valid_Physical_Dev (Seg1, Seg1_Len) then
            if Pos > Len then
               --  Single segment device root (e.g. SATA1/)
               if Find_Child_Locked (0, Seg1, Seg1_Len, Want_Dir => True) = Invalid_Node then
                  Res := Alloc_Node_Locked (Node_Dir, 0, Seg1, Seg1_Len, Effective_Mode);
                  if Res /= Invalid_Node then
                     Nodes (Natural (Res)).FS_Kind  := FS_Physical;
                     Nodes (Natural (Res)).FS_Flags := Flags;
                  end if;
               end if;
            elsif Next_Segment (Path, Len, Pos, Seg2, Seg2_Len)
              and then Pos > Len
              and then Is_Valid_Part_Num (Seg2, Seg2_Len)
            then
               --  Device + partition root (e.g. SATA1/4/); auto-create parent device if absent
               Dev_Id := Find_Child_Locked (0, Seg1, Seg1_Len, Want_Dir => True);
               if Dev_Id = Invalid_Node then
                  Dev_Id := Alloc_Node_Locked (Node_Dir, 0, Seg1, Seg1_Len, Default_Dir_Mode);
                  if Dev_Id /= Invalid_Node then
                     Nodes (Natural (Dev_Id)).FS_Kind  := FS_Physical;
                     Nodes (Natural (Dev_Id)).FS_Flags := 0;
                     Created_Dev := True;
                  end if;
               elsif Nodes (Natural (Dev_Id)).Kind /= Node_Dir
                 or else Nodes (Natural (Dev_Id)).FS_Kind /= FS_Physical
               then
                  Dev_Id := Invalid_Node;
               end if;

               if Dev_Id /= Invalid_Node
                 and then Find_Child_Locked (Dev_Id, Seg2, Seg2_Len, Want_Dir => True) = Invalid_Node
               then
                  Res := Alloc_Node_Locked (Node_Dir, Dev_Id, Seg2, Seg2_Len, Effective_Mode);
                  if Res /= Invalid_Node then
                     Nodes (Natural (Res)).FS_Kind  := FS_Physical;
                     Nodes (Natural (Res)).FS_Flags := Flags;
                  elsif Created_Dev then
                     Clear_Node_Locked (Dev_Id);
                  end if;
               elsif Created_Dev then
                  Clear_Node_Locked (Dev_Id);
               end if;
            end if;
         end if;

      else
         --  FS_Ram or FS_Custom: top-level root or under an existing directory
         if Pos > Len then
            if not (Seg1_Len = 1 and then (Seg1 (1) = 'R' or else Seg1 (1) = 'D'))
              and then Find_Child_Locked (0, Seg1, Seg1_Len, Want_Dir => True) = Invalid_Node
            then
               Res := Alloc_Node_Locked (Node_Dir, 0, Seg1, Seg1_Len, Effective_Mode);
               if Res /= Invalid_Node then
                  Nodes (Natural (Res)).FS_Kind  := FS_Kind;
                  Nodes (Natural (Res)).FS_Flags := Flags;
               end if;
            end if;
         elsif Resolve_Parent_Locked (WDir_Id, Path, Len, Parent_Id, Leaf, Leaf_Len)
           and then not Is_Read_Only_Locked (Parent_Id)
           and then Find_Child_Locked (Parent_Id, Leaf, Leaf_Len, Want_Dir => True) = Invalid_Node
         then
            Res := Alloc_Node_Locked (Node_Dir, Parent_Id, Leaf, Leaf_Len, Effective_Mode);
            if Res /= Invalid_Node then
               Nodes (Natural (Res)).FS_Kind  := FS_Kind;
               Nodes (Natural (Res)).FS_Flags := Flags;
            end if;
         end if;
      end if;

      Unlock_VFS;
      return Res;
   end Register_FS;

   function Resolve
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64) return Unsigned_64
   is
      Path : String (1 .. Max_Path_Len);
      Len  : Natural;
      Res  : Unsigned_64;
   begin
      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return Invalid_Node;
      end if;

      Lock_VFS;
      Res := Resolve_Locked (WDir_Id, Path, Len);
      Unlock_VFS;
      return Res;
   end Resolve;

   function Get_WDir
     (Dir_Id  : Unsigned_64;
      Buf_VA  : Unsigned_64;
      Buf_Len : Unsigned_64) return Integer_64
   is
      Chain     : array (1 .. Max_Nodes) of Unsigned_64;
      Depth     : Natural := 0;
      Cur       : Unsigned_64 := Dir_Id;
      Total_Len : Unsigned_64 := 0;
      Off       : Unsigned_64 := 0;
      Ok        : Boolean := True;
      Res       : Integer_64 := -1;
   begin
      if Buf_VA = 0 or else Buf_Len = 0 then
         return -1;
      end if;

      Lock_VFS;
      if not Valid_Id (Dir_Id) or else Nodes (Natural (Dir_Id)).Kind /= Node_Dir then
         Unlock_VFS;
         return -1;
      end if;

      while Cur /= 0 loop
         if not Valid_Id (Cur) or else Depth >= Max_Nodes then
            Ok := False;
            exit;
         end if;
         Depth := Depth + 1;
         Chain (Depth) := Cur;
         Total_Len := Total_Len + Unsigned_64 (Nodes (Natural (Cur)).Name_Len) + 1;
         Cur := Nodes (Natural (Cur)).Parent;
      end loop;

      if Ok and then Depth > 0 and then Total_Len <= Buf_Len then
         for I in reverse 1 .. Depth loop
            declare
               N : VFS_Node renames Nodes (Natural (Chain (I)));
            begin
               for K in 1 .. N.Name_Len loop
                  Write_Byte (Buf_VA + Off, N.Name (K));
                  Off := Off + 1;
               end loop;
               Write_Byte (Buf_VA + Off, '/');
               Off := Off + 1;
            end;
         end loop;
         Res := Integer_64 (Off);
      end if;

      Unlock_VFS;
      return Res;
   end Get_WDir;

   function Dir_List
     (WDir_Id     : Unsigned_64;
      Path_Addr   : System.Address;
      Path_Len    : Unsigned_64;
      Buf_VA      : Unsigned_64;
      Max_Entries : Unsigned_64) return Integer_64
   is
      Path      : String (1 .. Max_Path_Len);
      Len       : Natural;
      Target_Id : Unsigned_64;
      Count     : Unsigned_64 := 0;
   begin
      if Max_Entries > 0 and then Buf_VA = 0 then
         return -1;
      end if;

      if Path_Addr = System.Null_Address and then Path_Len = 0 then
         --  List top-level roots (Parent = 0)
         Lock_VFS;
         Target_Id := 0;
      else
         if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
            return -1;
         end if;

         --  Directories MUST end with '/'
         if Path (Len) /= '/' then
            return -1;
         end if;

         Lock_VFS;
         Target_Id := Resolve_Locked (WDir_Id, Path, Len);
         if Target_Id = Invalid_Node then
            Unlock_VFS;
            return -1;
         end if;
      end if;

      for I in Nodes'Range loop
         if Nodes (I).Kind /= Node_Unused and then Nodes (I).Parent = Target_Id then
            if Max_Entries = 0 then
               Count := Count + 1;
            elsif Count < Max_Entries then
               declare
                  Dst : Dir_Entry
                    with Import,
                         Address => To_Address (Integer_Address (Buf_VA + Count * Dir_Entry_Size));
               begin
                  Dst.Kind     := Nodes (I).Kind;
                  Dst.Mode     := Nodes (I).Mode;
                  Dst.Size     := Nodes (I).Size;
                  Dst.Name_Len := Unsigned_32 (Nodes (I).Name_Len);
                  Dst.Reserved := 0;
                  for K in 1 .. Max_Name_Len loop
                     if K <= Nodes (I).Name_Len then
                        Dst.Name (K) := Nodes (I).Name (K);
                     else
                        Dst.Name (K) := ASCII.NUL;
                     end if;
                  end loop;
               end;
               Count := Count + 1;
            end if;
         end if;
      end loop;

      Unlock_VFS;
      return Integer_64 (Count);
   end Dir_List;

   function Mkdir
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_32 := Default_Dir_Mode) return Integer_64
   is
      Path      : String (1 .. Max_Path_Len);
      Len       : Natural;
      Parent_Id : Unsigned_64;
      Leaf      : Name_Buf;
      Leaf_Len  : Natural;
      Id        : Unsigned_64;
   begin
      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return -1;
      end if;

      --  Directories MUST end with '/'
      if Path (Len) /= '/' then
         return -1;
      end if;

      Lock_VFS;
      if not Resolve_Parent_Locked (WDir_Id, Path, Len, Parent_Id, Leaf, Leaf_Len) then
         Unlock_VFS;
         return -1;
      end if;

      if Is_Read_Only_Locked (Parent_Id) then
         Unlock_VFS;
         return -1;
      end if;

      if Find_Child_Locked (Parent_Id, Leaf, Leaf_Len, Want_Dir => True) /= Invalid_Node then
         Unlock_VFS;
         return -1;
      end if;

      Id := Alloc_Node_Locked (Node_Dir, Parent_Id, Leaf, Leaf_Len, Mode and 16#000F_FFFF#);
      Unlock_VFS;
      return (if Id /= Invalid_Node then 0 else -1);
   end Mkdir;

   function Mkfil
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_32 := Default_File_Mode) return Integer_64
   is
      Path      : String (1 .. Max_Path_Len);
      Len       : Natural;
      Parent_Id : Unsigned_64;
      Leaf      : Name_Buf;
      Leaf_Len  : Natural;
      Id        : Unsigned_64;
   begin
      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return -1;
      end if;

      --  Files MUST NOT end with '/'
      if Path (Len) = '/' then
         return -1;
      end if;

      Lock_VFS;
      if not Resolve_Parent_Locked (WDir_Id, Path, Len, Parent_Id, Leaf, Leaf_Len) then
         Unlock_VFS;
         return -1;
      end if;

      if Is_Read_Only_Locked (Parent_Id) then
         Unlock_VFS;
         return -1;
      end if;

      if Find_Child_Locked (Parent_Id, Leaf, Leaf_Len, Want_Dir => False) /= Invalid_Node then
         Unlock_VFS;
         return -1;
      end if;

      Id := Alloc_Node_Locked (Node_File, Parent_Id, Leaf, Leaf_Len, Mode and 16#000F_FFFF#);
      Unlock_VFS;
      return (if Id /= Invalid_Node then 0 else -1);
   end Mkfil;

   function Open
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Flags     : Unsigned_32) return Unsigned_64
   is
      Path      : String (1 .. Max_Path_Len);
      Len       : Natural;
      Parent_Id : Unsigned_64;
      Leaf      : Name_Buf;
      Leaf_Len  : Natural;
      Id        : Unsigned_64;
   begin
      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return Invalid_Node;
      end if;

      if Path (Len) = '/' then
         return Invalid_Node; -- Use Resolve / Mkdir / Dir_List for directories
      end if;

      Lock_VFS;
      Id := Resolve_Locked (WDir_Id, Path, Len);
      if Id = Invalid_Node and then (Flags and Open_Create) /= 0 then
         if Resolve_Parent_Locked (WDir_Id, Path, Len, Parent_Id, Leaf, Leaf_Len)
           and then not Is_Read_Only_Locked (Parent_Id)
         then
            Id := Alloc_Node_Locked (Node_File, Parent_Id, Leaf, Leaf_Len, Default_File_Mode);
         end if;
      elsif Id /= Invalid_Node
        and then ((Flags and Open_Write) /= 0 or else (Flags and Open_Trunc) /= 0)
        and then Is_Read_Only_Locked (Id)
      then
         Unlock_VFS;
         return Invalid_Node;
      end if;

      if Id /= Invalid_Node and then (Flags and Open_Trunc) /= 0 then
         if Nodes (Natural (Id)).Kind = Node_File then
            Nodes (Natural (Id)).Size := 0;
         end if;
      end if;

      Unlock_VFS;
      return Id;
   end Open;

   function Read
     (Node_Id : Unsigned_64;
      Offset  : in out Unsigned_64;
      Buf_VA  : Unsigned_64;
      Len     : Unsigned_64) return Integer_64
   is
   begin
      if not Valid_Id (Node_Id) then
         return -1;
      end if;
      if Len = 0 then
         return 0;
      end if;

      Lock_VFS;
      declare
         N : VFS_Node renames Nodes (Natural (Node_Id));
      begin
         if N.Kind /= Node_File then
            Unlock_VFS;
            return -1;
         end if;

         if Offset >= N.Size then
            Unlock_VFS;
            return 0; -- EOF
         end if;

         declare
            Avail : constant Unsigned_64 := N.Size - Offset;
            Chunk : constant Unsigned_64 := (if Len < Avail then Len else Avail);
         begin
            for I in 0 .. Chunk - 1 loop
               declare
                  Dst : Unsigned_8
                    with Import,
                         Address => To_Address (Integer_Address (Buf_VA + I));
               begin
                  Dst := N.Data (Natural (Offset + I));
               end;
            end loop;
            Offset := Offset + Chunk;
            Unlock_VFS;
            return Integer_64 (Chunk);
         end;
      end;
   end Read;

   function Write
     (Node_Id : Unsigned_64;
      Offset  : in out Unsigned_64;
      Buf_VA  : Unsigned_64;
      Len     : Unsigned_64) return Integer_64
   is
   begin
      if not Valid_Id (Node_Id) then
         return -1;
      end if;
      if Len = 0 then
         return 0;
      end if;

      Lock_VFS;
      declare
         N : VFS_Node renames Nodes (Natural (Node_Id));
      begin
         if N.Kind /= Node_File or else Is_Read_Only_Locked (Node_Id) then
            Unlock_VFS;
            return -1;
         end if;

         if Offset >= Unsigned_64 (Max_File_Bytes) then
            Unlock_VFS;
            return -1;
         end if;

         declare
            Space : constant Unsigned_64 := Unsigned_64 (Max_File_Bytes) - Offset;
            Chunk : constant Unsigned_64 := (if Len < Space then Len else Space);
         begin
            for I in 0 .. Chunk - 1 loop
               declare
                  Src : Unsigned_8
                    with Import,
                         Address => To_Address (Integer_Address (Buf_VA + I));
               begin
                  N.Data (Natural (Offset + I)) := Src;
               end;
            end loop;
            Offset := Offset + Chunk;
            if Offset > N.Size then
               N.Size := Offset;
            end if;
            Unlock_VFS;
            return Integer_64 (Chunk);
         end;
      end;
   end Write;

   function Get_Attrs
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Out_Attrs : out Attrs_Record) return Integer_64
   is
      Path : String (1 .. Max_Path_Len);
      Len  : Natural;
      Id   : Unsigned_64;
   begin
      Out_Attrs := (Kind => Node_Unused, Mode => 0, Size => 0, Owner => 0, Group => 0);
      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return -1;
      end if;

      Lock_VFS;
      Id := Resolve_Locked (WDir_Id, Path, Len);
      if Id = Invalid_Node then
         Unlock_VFS;
         return -1;
      end if;

      Out_Attrs :=
        (Kind  => Nodes (Natural (Id)).Kind,
         Mode  => Nodes (Natural (Id)).Mode,
         Size  => Nodes (Natural (Id)).Size,
         Owner => Nodes (Natural (Id)).Owner,
         Group => Nodes (Natural (Id)).Group);
      Unlock_VFS;
      return 0;
   end Get_Attrs;

   function Set_Attrs
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_32) return Integer_64
   is
      Path : String (1 .. Max_Path_Len);
      Len  : Natural;
      Id   : Unsigned_64;
   begin
      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return -1;
      end if;

      Lock_VFS;
      Id := Resolve_Locked (WDir_Id, Path, Len);
      if Id = Invalid_Node or else Is_Read_Only_Locked (Id) then
         Unlock_VFS;
         return -1;
      end if;

      Nodes (Natural (Id)).Mode := Mode and 16#000F_FFFF#;
      Unlock_VFS;
      return 0;
   end Set_Attrs;

   function Unlink
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64) return Integer_64
   is
      Path : String (1 .. Max_Path_Len);
      Len  : Natural;
      Id   : Unsigned_64;
   begin
      if not Copy_Path (Path_Addr, Path_Len, Path, Len) then
         return -1;
      end if;

      Lock_VFS;
      Id := Resolve_Locked (WDir_Id, Path, Len);
      if Id = Invalid_Node then
         Unlock_VFS;
         return -1;
      end if;

      --  Prevent deleting top-level roots
      if Nodes (Natural (Id)).Parent = 0 then
         Unlock_VFS;
         return -1;
      end if;

      --  Respect read-only filesystems
      if Is_Read_Only_Locked (Id) then
         Unlock_VFS;
         return -1;
      end if;

      --  Check deletable bit (owner Perm_D)
      if (Nodes (Natural (Id)).Mode and Perm_D) = 0 then
         Unlock_VFS;
         return -1;
      end if;

      --  For directories, ensure empty before removing
      if Nodes (Natural (Id)).Kind = Node_Dir then
         for I in Nodes'Range loop
            if Nodes (I).Kind /= Node_Unused and then Nodes (I).Parent = Id then
               Unlock_VFS;
               return -1;
            end if;
         end loop;
      end if;

      Clear_Node_Locked (Id);
      Unlock_VFS;
      return 0;
   end Unlink;

   function File_Size (Node_Id : Unsigned_64) return Unsigned_64 is
      Sz : Unsigned_64 := 0;
   begin
      if not Valid_Id (Node_Id) then
         return 0;
      end if;
      Lock_VFS;
      if Nodes (Natural (Node_Id)).Kind = Node_File then
         Sz := Nodes (Natural (Node_Id)).Size;
      end if;
      Unlock_VFS;
      return Sz;
   end File_Size;

   function Get_Kind (Node_Id : Unsigned_64) return Node_Kind is
      K : Node_Kind := Node_Unused;
   begin
      if not Valid_Id (Node_Id) then
         return Node_Unused;
      end if;
      Lock_VFS;
      K := Nodes (Natural (Node_Id)).Kind;
      Unlock_VFS;
      return K;
   end Get_Kind;

   function Root_Node return Unsigned_64 is
   begin
      return R_Root_Id;
   end Root_Node;

end VFS;
