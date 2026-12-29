with Interfaces;
with System;
with System.Storage_Elements;
with SWKT_Atomics;
with Heap;

package body MPSC_Inbox is
   use Interfaces;
   use System.Storage_Elements;

   Ring_Capacity : constant := 32; -- Power of 2
   Ring_Mask     : constant Unsigned_64 := Unsigned_64 (Ring_Capacity - 1);
   Sign_Bit      : constant Unsigned_64 := Shift_Left (1, 63);

   type Pad_Words is array (1 .. 7) of Unsigned_64;

   type Index_Line is record
      Value : Unsigned_64 := 0;
      Pad   : Pad_Words   := (others => 0);
   end record
     with Alignment => 64;

   type Inbox_Slot is record
      Seq : Unsigned_64 := 0;
      Msg : IPI_Message := (others => <>);
   end record
     with Alignment => 8;

   type Slot_Array is array (0 .. Ring_Capacity - 1) of Inbox_Slot;

   type Inbox_Record is record
      Head  : Index_Line;
      Tail  : Index_Line;
      Slots : Slot_Array;
   end record
     with Alignment => 64;

   Inbox_Stride : constant Unsigned_64 :=
     ((Unsigned_64 (Inbox_Record'Size) + 7) / 8 + 63) and not 63;

   Total_CPUs : Positive    := 1;
   Base_Addr  : Unsigned_64 := 0;

   function Align4K (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + 16#FFF#) and not 16#FFF#;
   end Align4K;

   function Inbox_Addr (Dst : CPU_ID) return System.Address is
   begin
      return To_Address (Integer_Address (Base_Addr + Unsigned_64 (Dst) * Inbox_Stride));
   end Inbox_Addr;

   procedure Init (Count : Positive) is
      Raw : System.Address;
   begin
      Total_CPUs := Count;
      if Count <= 1 then
         Base_Addr := 0;
         return;
      end if;

      Raw := Heap.Alloc (Heap.Low_Heap, Align4K (Unsigned_64 (Count) * Inbox_Stride));
      if To_Integer (Raw) = 0 then
         Base_Addr := 0;
         return;
      end if;

      Base_Addr := Unsigned_64 (To_Integer (Raw));
      for D in 0 .. Count - 1 loop
         declare
            Q : Inbox_Record
              with Import, Address => Inbox_Addr (D);
         begin
            Q.Head.Value := 0;
            Q.Tail.Value := 0;
            for I in 0 .. Ring_Capacity - 1 loop
               Q.Slots (I).Seq := Unsigned_64 (I);
               Q.Slots (I).Msg := (others => <>);
            end loop;
         end;
      end loop;
   end Init;

   function Has_Space (Dst : CPU_ID) return Boolean is
   begin
      if Base_Addr = 0 or else Dst >= Total_CPUs then
         return False;
      end if;

      declare
         Q : Inbox_Record
           with Import, Address => Inbox_Addr (Dst);
         H : constant Unsigned_64 :=
           SWKT_Atomics.Load_Acquire_U64 (Q.Head.Value'Address);
         T : constant Unsigned_64 :=
           SWKT_Atomics.Load_Acquire_U64 (Q.Tail.Value'Address);
      begin
         return (H - T) < Unsigned_64 (Ring_Capacity);
      end;
   end Has_Space;

   function Push (Dst : CPU_ID; Msg : IPI_Message) return Boolean is
      Saved : Unsigned_64;
   begin
      if Base_Addr = 0 or else Dst >= Total_CPUs then
         return False;
      end if;

      --  Keep local IRQs masked across CAS-reserve -> Msg-write -> Seq-publish
      Saved := SWKT_Atomics.Save_And_Mask_IRQ;
      declare
         Q    : Inbox_Record
           with Import, Address => Inbox_Addr (Dst);
         Pos  : Unsigned_64 := SWKT_Atomics.Load_Acquire_U64 (Q.Head.Value'Address);
         Idx  : Natural;
         Seq  : Unsigned_64;
         Diff : Unsigned_64;
      begin
         loop
            Idx  := Natural (Pos and Ring_Mask);
            Seq  := SWKT_Atomics.Load_Acquire_U64 (Q.Slots (Idx).Seq'Address);
            Diff := Seq - Pos;

            if Diff = 0 then
               if SWKT_Atomics.CAS_U64 (Q.Head.Value'Address, Pos, Pos + 1) then
                  exit;
               end if;
               Pos := SWKT_Atomics.Load_Acquire_U64 (Q.Head.Value'Address);
            elsif (Diff and Sign_Bit) /= 0 then
               SWKT_Atomics.Restore_DAIF (Saved);
               return False;
            else
               Pos := SWKT_Atomics.Load_Acquire_U64 (Q.Head.Value'Address);
            end if;
         end loop;

         Q.Slots (Idx).Msg := Msg;
         SWKT_Atomics.Store_Release_U64 (Q.Slots (Idx).Seq'Address, Pos + 1);
      end;

      SWKT_Atomics.Restore_DAIF (Saved);
      return True;
   end Push;

   function Pop (Dst : CPU_ID; Msg : out IPI_Message) return Boolean is
   begin
      if Base_Addr = 0 or else Dst >= Total_CPUs then
         Msg := (others => <>);
         return False;
      end if;

      declare
         Q   : Inbox_Record
           with Import, Address => Inbox_Addr (Dst);
         Pos : constant Unsigned_64 := Q.Tail.Value;
         Idx : constant Natural     := Natural (Pos and Ring_Mask);
         Seq : constant Unsigned_64 :=
           SWKT_Atomics.Load_Acquire_U64 (Q.Slots (Idx).Seq'Address);
      begin
         if Seq /= Pos + 1 then
            Msg := (others => <>);
            return False;
         end if;

         Msg          := Q.Slots (Idx).Msg;
         Q.Tail.Value := Pos + 1;
         SWKT_Atomics.Store_Release_U64
           (Q.Slots (Idx).Seq'Address, Pos + Unsigned_64 (Ring_Capacity));
         return True;
      end;
   end Pop;
end MPSC_Inbox;
