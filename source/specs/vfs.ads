with Interfaces;
with System;

package VFS is
   use Interfaces;

   Max_Nodes      : constant := 64;
   Max_Name_Len   : constant := 32;
   Max_Path_Len   : constant := 128;
   Max_File_Bytes : constant := 4096; -- Initial in-memory ramfs cap per file

   Invalid_Node   : constant Unsigned_64 := 0;

   --  5 primary privilege attributes per principal (20 bits total)
   Perm_R         : constant Unsigned_32 := 16#01#; -- Readable
   Perm_W         : constant Unsigned_32 := 16#02#; -- Writeable
   Perm_X         : constant Unsigned_32 := 16#04#; -- Executable
   Perm_L         : constant Unsigned_32 := 16#08#; -- Linkable
   Perm_D         : constant Unsigned_32 := 16#10#; -- Deletable
   Perm_All       : constant Unsigned_32 := 16#1F#;

   Shift_Owner    : constant Natural := 0;   -- Bits  0.. 4
   Shift_Group    : constant Natural := 5;   -- Bits  5.. 9
   Shift_Other    : constant Natural := 10;  -- Bits 10..14
   Shift_Daemon   : constant Natural := 15;  -- Bits 15..19

   Default_Dir_Mode  : constant Unsigned_32 :=
     Shift_Left (Perm_R or Perm_W or Perm_X or Perm_L or Perm_D, Shift_Owner)
     or Shift_Left (Perm_R or Perm_X or Perm_L, Shift_Group)
     or Shift_Left (Perm_R or Perm_X, Shift_Other)
     or Shift_Left (Perm_R or Perm_W or Perm_X or Perm_L, Shift_Daemon);

   Default_File_Mode : constant Unsigned_32 :=
     Shift_Left (Perm_R or Perm_W or Perm_L or Perm_D, Shift_Owner)
     or Shift_Left (Perm_R or Perm_L, Shift_Group)
     or Shift_Left (Perm_R, Shift_Other)
     or Shift_Left (Perm_R or Perm_W, Shift_Daemon);

   Default_Exec_Mode : constant Unsigned_32 :=
     Shift_Left (Perm_R or Perm_W or Perm_X or Perm_L or Perm_D, Shift_Owner)
     or Shift_Left (Perm_R or Perm_X, Shift_Group)
     or Shift_Left (Perm_R or Perm_X, Shift_Other)
     or Shift_Left (Perm_R or Perm_X, Shift_Daemon);

   --  Open flags for sys_open (0x10)
   Open_Read      : constant Unsigned_32 := 16#01#;
   Open_Write     : constant Unsigned_32 := 16#02#;
   Open_Create    : constant Unsigned_32 := 16#04#;
   Open_Trunc     : constant Unsigned_32 := 16#08#;

   --  Seek whence values for sys_lseek (0x14)
   Seek_Set       : constant Unsigned_64 := 0;
   Seek_Cur       : constant Unsigned_64 := 1;
   Seek_End       : constant Unsigned_64 := 2;

   --  Filesystem kinds for sys_regfs (0x28)
   FS_None        : constant Unsigned_32 := 0;
   FS_Virtual     : constant Unsigned_32 := 1; -- V* (V1/, V_example/)
   FS_Physical    : constant Unsigned_32 := 2; -- PFS: SATA1/, IDE0/, NVME0/, SATA1/4/
   FS_Ram         : constant Unsigned_32 := 3; -- Generic in-memory FS root / mount
   FS_Custom      : constant Unsigned_32 := 4; -- Generic / user-defined FS root / mount

   --  Flags for sys_regfs (0x28)
   FS_Flag_ReadOnly  : constant Unsigned_32 := 16#01#;
   FS_Flag_Removable : constant Unsigned_32 := 16#02#;

   Dir_Entry_Size : constant Unsigned_64 := 56;

   type Node_Kind is
     (Node_Unused,
      Node_Dir,
      Node_File,
      Node_Device);
   for Node_Kind use
     (Node_Unused => 0,
      Node_Dir    => 1,
      Node_File   => 2,
      Node_Device => 3);
   for Node_Kind'Size use 32;

   --  ABI struct for sys_getattrs (0x24) / sys_chattrs (0x23)
   type Attrs_Record is record
      Kind  : Node_Kind   := Node_Unused; -- +0x00
      Mode  : Unsigned_32 := 0;           -- +0x04 (4 x 5-bit R/W/X/L/D mask)
      Size  : Unsigned_64 := 0;           -- +0x08
      Owner : Unsigned_32 := 0;           -- +0x10
      Group : Unsigned_32 := 0;           -- +0x14
   end record
     with Convention => C,
          Size       => 24 * 8;

   subtype Entry_Name_Buf is String (1 .. Max_Name_Len);

   --  ABI struct for sys_dirlist (0x26); 56 bytes, 8-byte aligned
   type Dir_Entry is record
      Kind     : Node_Kind;      -- +0x00
      Mode     : Unsigned_32;    -- +0x04 (4 x 5-bit R/W/X/L/D mask)
      Size     : Unsigned_64;    -- +0x08
      Name_Len : Unsigned_32;    -- +0x10
      Reserved : Unsigned_32;    -- +0x14
      Name     : Entry_Name_Buf; -- +0x18 (NUL-padded)
   end record
     with Convention => C,
          Size       => 56 * 8;

   --  Explicit initialization (creates R/, D/, and default R/ layout)
   procedure Init;

   --  Register a user-definable virtual filesystem root (e.g. "V1" or "V_example")
   --  Returns root directory Node_Id (1-based), or Invalid_Node on bad name / full pool.
   function Register_Virtual_Root
     (Name_Addr : System.Address;
      Name_Len  : Unsigned_64;
      Mode      : Unsigned_32 := Default_Dir_Mode) return Unsigned_64;

   --  Universal filesystem registration for sys_regfs (0x28).
   --  Path must end with '/' and must not start with '/'.
   --  Returns registered Node_Id (>= 1), or Invalid_Node on error.
   function Register_FS
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      FS_Kind   : Unsigned_32;
      Mode      : Unsigned_32 := Default_Dir_Mode;
      Flags     : Unsigned_32 := 0) return Unsigned_64;

   --  Resolve a path (absolute from R/, D/, V*, DEV/PART/ or relative to WDir_Id).
   --  Enforces: no leading '/', trailing '/' required for directories, case-sensitive.
   function Resolve
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64) return Unsigned_64;

   --  Format canonical working directory path (trailing '/', no leading '/') into Buf_VA.
   --  Returns byte length written, or -1 on invalid Dir_Id / insufficient buffer.
   function Get_WDir
     (Dir_Id  : Unsigned_64;
      Buf_VA  : Unsigned_64;
      Buf_Len : Unsigned_64) return Integer_64;

   --  List directory entries at Path (trailing '/' required, no leading '/').
   --  Path_Addr = Null_Address and Path_Len = 0 lists top-level roots (Parent = 0).
   --  Max_Entries = 0 returns total child count without writing to Buf_VA.
   function Dir_List
     (WDir_Id     : Unsigned_64;
      Path_Addr   : System.Address;
      Path_Len    : Unsigned_64;
      Buf_VA      : Unsigned_64;
      Max_Entries : Unsigned_64) return Integer_64;

   --  Create a directory (path MUST end with '/'). Returns 0 or -1.
   function Mkdir
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_32 := Default_Dir_Mode) return Integer_64;

   --  Create a regular file (path MUST NOT end with '/'). Returns 0 or -1.
   function Mkfil
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_32 := Default_File_Mode) return Integer_64;

   --  Open an existing file (or create with Open_Create). Returns Node_Id or Invalid_Node.
   function Open
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Flags     : Unsigned_32) return Unsigned_64;

   --  Read/Write at Offset (advances Offset in place on success).
   function Read
     (Node_Id : Unsigned_64;
      Offset  : in out Unsigned_64;
      Buf_VA  : Unsigned_64;
      Len     : Unsigned_64) return Integer_64;

   function Write
     (Node_Id : Unsigned_64;
      Offset  : in out Unsigned_64;
      Buf_VA  : Unsigned_64;
      Len     : Unsigned_64) return Integer_64;

   function Get_Attrs
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Out_Attrs : out Attrs_Record) return Integer_64;

   function Set_Attrs
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_32) return Integer_64;

   function Unlink
     (WDir_Id   : Unsigned_64;
      Path_Addr : System.Address;
      Path_Len  : Unsigned_64) return Integer_64;

   function File_Size (Node_Id : Unsigned_64) return Unsigned_64;
   function Get_Kind  (Node_Id : Unsigned_64) return Node_Kind;
   function Root_Node return Unsigned_64; -- Node_Id of "R/"

end VFS;
