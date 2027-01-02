with Interfaces;

package Pipes is
   use Interfaces;

   Max_Pipes     : constant := 32;
   Pipe_Buf_Size : constant := 1024; -- Power of two

   --  Allocate a ring buffer (returns 1-based ID, or 0 if pool exhausted)
   function Alloc_Pipe
     (Init_Readers : Unsigned_32 := 1;
      Init_Writers : Unsigned_32 := 1) return Unsigned_32;

   procedure Add_Ref
     (Id        : Unsigned_32;
      Add_Read  : Boolean;
      Add_Write : Boolean);

   procedure Release_Ref
     (Id        : Unsigned_32;
      Dec_Read  : Boolean;
      Dec_Write : Boolean);

   --  Returns bytes read, 0 on EOF (empty + Writers = 0), or -1 on bad ID
   function Read
     (Id     : Unsigned_32;
      Buf_VA : Unsigned_64;
      Len    : Unsigned_64) return Integer_64;

   --  Returns bytes written, or -1 on broken pipe (Readers = 0) / bad ID.
   --  Nonblock_If_Full avoids single-thread self-deadlock on loopback pipes.
   function Write
     (Id               : Unsigned_32;
      Buf_VA           : Unsigned_64;
      Len              : Unsigned_64;
      Nonblock_If_Full : Boolean := False) return Integer_64;

end Pipes;
