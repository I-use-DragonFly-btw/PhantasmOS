with System;
with System.Machine_Code;
with System.Storage_Elements;
with SWKT;
with SWKT_Atomics;

package body Pipes is
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;
   use Interfaces;

   Pipe_Buf_Mask : constant Unsigned_32 := Unsigned_32 (Pipe_Buf_Size - 1);

   type Pipe_Buf_Array is array (0 .. Pipe_Buf_Size - 1) of Unsigned_8;

   --  No default field expressions so GNAT emits zero elaboration code;
   --  Alloc_Pipe initializes every field before publishing In_Use = 1.
   type Pipe_Record is record
      Lock    : aliased Unsigned_32;
      In_Use  : aliased Unsigned_32;
      Head    : Unsigned_32;
      Tail    : Unsigned_32;
      Count   : Unsigned_32;
      Readers : Unsigned_32;
      Writers : Unsigned_32;
      Pad     : Unsigned_32;
      Buf     : Pipe_Buf_Array;
   end record
     with Alignment => 64;

   type Pipe_Array is array (0 .. Max_Pipes - 1) of Pipe_Record;

   Pipe_Pool : Pipe_Array;
   Pool_Lock : aliased Unsigned_32 := 0;

   procedure Lock_Spin (Lock_Addr : System.Address) is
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
           Inputs   => System.Address'Asm_Input ("r", Lock_Addr),
           Clobber  => "cc,memory",
           Volatile => True);
   end Lock_Spin;

   procedure Unlock_Spin (Lock_Addr : System.Address) is
   begin
      SWKT_Atomics.Store_Release_U32 (Lock_Addr, 0);
      Asm (Template => "sev", Volatile => True);
   end Unlock_Spin;

   function Alloc_Pipe
     (Init_Readers : Unsigned_32 := 1;
      Init_Writers : Unsigned_32 := 1) return Unsigned_32
   is
   begin
      if Init_Readers = 0 and then Init_Writers = 0 then
         return 0;
      end if;

      Lock_Spin (Pool_Lock'Address);
      for I in Pipe_Pool'Range loop
         if Pipe_Pool (I).In_Use = 0 then
            Lock_Spin (Pipe_Pool (I).Lock'Address);
            if Pipe_Pool (I).In_Use = 0 then
               Pipe_Pool (I).Head    := 0;
               Pipe_Pool (I).Tail    := 0;
               Pipe_Pool (I).Count   := 0;
               Pipe_Pool (I).Readers := Init_Readers;
               Pipe_Pool (I).Writers := Init_Writers;
               Pipe_Pool (I).Pad     := 0;
               SWKT_Atomics.Store_Release_U32 (Pipe_Pool (I).In_Use'Address, 1);
               Unlock_Spin (Pipe_Pool (I).Lock'Address);
               Unlock_Spin (Pool_Lock'Address);
               return Unsigned_32 (I + 1);
            end if;
            Unlock_Spin (Pipe_Pool (I).Lock'Address);
         end if;
      end loop;
      Unlock_Spin (Pool_Lock'Address);
      return 0;
   end Alloc_Pipe;

   procedure Add_Ref
     (Id        : Unsigned_32;
      Add_Read  : Boolean;
      Add_Write : Boolean)
   is
   begin
      if Id = 0 or else Id > Unsigned_32 (Max_Pipes) then
         return;
      end if;

      declare
         P : Pipe_Record renames Pipe_Pool (Natural (Id) - 1);
      begin
         Lock_Spin (P.Lock'Address);
         if P.In_Use /= 0 then
            if Add_Read then
               P.Readers := P.Readers + 1;
            end if;
            if Add_Write then
               P.Writers := P.Writers + 1;
            end if;
         end if;
         Unlock_Spin (P.Lock'Address);
      end;
   end Add_Ref;

   procedure Release_Ref
     (Id        : Unsigned_32;
      Dec_Read  : Boolean;
      Dec_Write : Boolean)
   is
      Should_Free : Boolean := False;
   begin
      if Id = 0 or else Id > Unsigned_32 (Max_Pipes) then
         return;
      end if;

      declare
         P : Pipe_Record renames Pipe_Pool (Natural (Id) - 1);
      begin
         Lock_Spin (P.Lock'Address);
         if P.In_Use /= 0 then
            if Dec_Read and then P.Readers > 0 then
               P.Readers := P.Readers - 1;
            end if;
            if Dec_Write and then P.Writers > 0 then
               P.Writers := P.Writers - 1;
            end if;
            Should_Free := (P.Readers = 0 and then P.Writers = 0);
         end if;
         Unlock_Spin (P.Lock'Address);

         if Should_Free then
            Lock_Spin (Pool_Lock'Address);
            Lock_Spin (P.Lock'Address);
            if P.In_Use /= 0 and then P.Readers = 0 and then P.Writers = 0 then
               P.Head  := 0;
               P.Tail  := 0;
               P.Count := 0;
               SWKT_Atomics.Store_Release_U32 (P.In_Use'Address, 0);
            end if;
            Unlock_Spin (P.Lock'Address);
            Unlock_Spin (Pool_Lock'Address);
         end if;
      end;
   end Release_Ref;

   function Read
     (Id     : Unsigned_32;
      Buf_VA : Unsigned_64;
      Len    : Unsigned_64) return Integer_64
   is
   begin
      if Id = 0 or else Id > Unsigned_32 (Max_Pipes) then
         return -1;
      end if;

      if Len = 0 then
         return 0;
      end if;

      declare
         P : Pipe_Record renames Pipe_Pool (Natural (Id) - 1);
      begin
         loop
            Lock_Spin (P.Lock'Address);
            if P.In_Use = 0 then
               Unlock_Spin (P.Lock'Address);
               return -1;
            end if;

            if P.Count > 0 then
               declare
                  Avail : constant Unsigned_64 := Unsigned_64 (P.Count);
                  Chunk : constant Unsigned_64 :=
                    (if Len < Avail then Len else Avail);
               begin
                  for I in 0 .. Chunk - 1 loop
                     declare
                        Dst : Unsigned_8
                          with Import,
                               Address => To_Address (Integer_Address (Buf_VA + I));
                     begin
                        Dst := P.Buf (Natural (P.Head));
                        P.Head := (P.Head + 1) and Pipe_Buf_Mask;
                     end;
                  end loop;
                  P.Count := P.Count - Unsigned_32 (Chunk);
                  Unlock_Spin (P.Lock'Address);
                  return Integer_64 (Chunk);
               end;
            end if;

            if P.Writers = 0 then
               Unlock_Spin (P.Lock'Address);
               return 0; -- EOF
            end if;

            Unlock_Spin (P.Lock'Address);
            SWKT.Yield;
         end loop;
      end;
   end Read;

   function Write
     (Id               : Unsigned_32;
      Buf_VA           : Unsigned_64;
      Len              : Unsigned_64;
      Nonblock_If_Full : Boolean := False) return Integer_64
   is
      Written : Unsigned_64 := 0;
   begin
      if Id = 0 or else Id > Unsigned_32 (Max_Pipes) then
         return -1;
      end if;

      if Len = 0 then
         return 0;
      end if;

      declare
         P : Pipe_Record renames Pipe_Pool (Natural (Id) - 1);
      begin
         while Written < Len loop
            Lock_Spin (P.Lock'Address);
            if P.In_Use = 0 then
               Unlock_Spin (P.Lock'Address);
               return (if Written > 0 then Integer_64 (Written) else -1);
            end if;

            if P.Readers = 0 then
               Unlock_Spin (P.Lock'Address);
               return (if Written > 0 then Integer_64 (Written) else -1);
            end if;

            declare
               Space : constant Unsigned_64 :=
                 Unsigned_64 (Pipe_Buf_Size) - Unsigned_64 (P.Count);
            begin
               if Space > 0 then
                  declare
                     Rem_Bytes : constant Unsigned_64 := Len - Written;
                     Chunk     : constant Unsigned_64 :=
                       (if Rem_Bytes < Space then Rem_Bytes else Space);
                  begin
                     for I in 0 .. Chunk - 1 loop
                        declare
                           Src : Unsigned_8
                             with Import,
                                  Address => To_Address (Integer_Address (Buf_VA + Written + I));
                        begin
                           P.Buf (Natural (P.Tail)) := Src;
                           P.Tail := (P.Tail + 1) and Pipe_Buf_Mask;
                        end;
                     end loop;
                     P.Count := P.Count + Unsigned_32 (Chunk);
                     Written := Written + Chunk;
                     Unlock_Spin (P.Lock'Address);
                  end;
               else
                  Unlock_Spin (P.Lock'Address);
                  if Nonblock_If_Full then
                     return Integer_64 (Written);
                  end if;
                  SWKT.Yield;
               end if;
            end;
         end loop;
      end;

      return Integer_64 (Written);
   end Write;

end Pipes;
