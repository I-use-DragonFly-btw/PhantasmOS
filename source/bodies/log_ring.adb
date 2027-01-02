with System;
with SWKT_Atomics;
with Per_CPU;
with UART;

package body Log_Ring is
   use System;

   Ring_Capacity : constant Unsigned_64 := 256; -- power of 2
   Ring_Mask     : constant Unsigned_64 := Ring_Capacity - 1;
   Max_Supported : constant := 8;

   type Entry_Array is array (0 .. Ring_Capacity - 1) of Log_Entry;

   type Per_CPU_Ring is record
   Write_Idx : Unsigned_64;
   Pad_W     : Unsigned_64;
   Read_Idx  : Unsigned_64;
   Pad_R     : Unsigned_64;
   Entries   : Entry_Array;
end record
  with Alignment => 64;

Rings        : array (0 .. Max_Supported - 1) of Per_CPU_Ring;
Active_CPUs  : Natural;
Drain_Cursor : Natural;

   procedure Init (Max_CPUs : Positive) is
   begin
      if Max_CPUs > Max_Supported then
         Active_CPUs := Max_Supported;
      else
         Active_CPUs := Max_CPUs;
      end if;

      for C in 0 .. Active_CPUs - 1 loop
         Rings (C).Write_Idx := 0;
         Rings (C).Read_Idx  := 0;
      end loop;
      Drain_Cursor := 0;
   end Init;

   procedure Push (Kind : Record_Kind; Seq : Unsigned_64; Value : Unsigned_64) is
      ID    : constant Natural     := Natural (Per_CPU.My_CPU_ID);
      W     : Unsigned_64;
      R     : Unsigned_64;
      Slot  : Unsigned_64;
   begin
      if ID >= Active_CPUs then
         return;
      end if;

      W := Rings (ID).Write_Idx;
      R := Rings (ID).Read_Idx; --  Acquire-like view for full check

      if (W - R) >= Ring_Capacity then
         return; --  Drop rather than block or contend
      end if;

      Slot := W and Ring_Mask;
      Rings (ID).Entries (Slot) :=
        (Kind  => Kind,
         CPU   => CPU_ID (ID),
         Seq   => Seq,
         Value => Value);

      SWKT_Atomics.DSB_ISH; --  Ensure entry payload is visible before Write_Idx
      Rings (ID).Write_Idx := W + 1;
   end Push;

   procedure Emit_Entry (E : Log_Entry) is
   begin
      case E.Kind is
         when Kind_None =>
            null;
         when Kind_Tick =>
            UART.Put_String ("CPU");
            UART.Put_Hex (Unsigned_64 (E.CPU));
            UART.Put_String (" Tick #");
            UART.Put_Hex (E.Seq);
            UART.Put_Char (ASCII.LF);
         when Kind_Event =>
            UART.Put_String ("CPU");
            UART.Put_Hex (Unsigned_64 (E.CPU));
            UART.Put_String (" Evt=");
            UART.Put_Hex (E.Seq);
            UART.Put_String (" Val=");
            UART.Put_Hex (E.Value);
            UART.Put_Char (ASCII.LF);
      end case;
   end Emit_Entry;

   procedure Drain_To_UART (Budget : Natural := 16) is
      Emitted : Natural := 0;
      CPU_Idx : Natural;
      W       : Unsigned_64;
      R       : Unsigned_64;
      Item    : Log_Entry;
   begin
      if Natural (Per_CPU.My_CPU_ID) /= 0 then
         return;
      end if;

      for Step in 0 .. Active_CPUs - 1 loop
         CPU_Idx := (Drain_Cursor + Step) rem Active_CPUs;
         while Emitted < Budget loop
            R := Rings (CPU_Idx).Read_Idx;
            W := Rings (CPU_Idx).Write_Idx;
            exit when R = W;

            SWKT_Atomics.DSB_ISH;
            Item := Rings (CPU_Idx).Entries (R and Ring_Mask);
            Rings (CPU_Idx).Read_Idx := R + 1;

            Emit_Entry (Item);
            Emitted := Emitted + 1;
         end loop;
      end loop;

      Drain_Cursor := (Drain_Cursor + 1) rem Active_CPUs;
   end Drain_To_UART;
end Log_Ring;
