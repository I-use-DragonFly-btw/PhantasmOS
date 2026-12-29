with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;
with Symbols;
with UART;

package body Diagnostics is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;

   type Arg_Kind is (Kind_Int, Kind_Str);

   procedure Zero_Pad (Dst : out String; Src : String) is
      Copy_Len : constant Natural :=
        (if Src'Length > Dst'Length then Dst'Length else Src'Length);
   begin
      for I in 0 .. Dst'Length - 1 loop
         if I < Copy_Len then
            Dst (Dst'First + I) := Src (Src'First + I);
         else
            Dst (Dst'First + I) := ASCII.NUL;
         end if;
      end loop;
   end Zero_Pad;

   procedure Put_Z_String (S : String) is
   begin
      for C of S loop
         exit when C = ASCII.NUL;
         if C = ASCII.LF then
            UART.Put_Char (ASCII.CR);
         end if;
         UART.Put_Char (C);
      end loop;
   end Put_Z_String;

   procedure Print_Func_From_Addr (Caller_Addr : Unsigned_64) is
      Name_Addr : constant System.Address := Symbols.Lookup (Caller_Addr);
      Len       : Natural := 0;
      Start     : Natural;
   begin
      if Name_Addr = System.Null_Address then
         UART.Put_String ("<unknown> (");
         UART.Put_Hex (Caller_Addr);
         UART.Put_Char (')');
         return;
      end if;

      loop
         declare
            C : Character
              with Import,
                   Volatile,
                   Address => Name_Addr + Storage_Offset (Len);
         begin
            exit when C = ASCII.NUL;
            Len := Len + 1;
         end;
      end loop;

      if Len = 0 then
         UART.Put_String ("<unknown> (");
         UART.Put_Hex (Caller_Addr);
         UART.Put_Char (')');
         return;
      end if;

      Start := (if Len > Max_Code_Len then Len - Max_Code_Len else 0);
      for I in Start .. Len - 1 loop
         declare
            C : Character
              with Import,
                   Volatile,
                   Address => Name_Addr + Storage_Offset (I);
         begin
            UART.Put_Char (C);
         end;
      end loop;
   end Print_Func_From_Addr;

   procedure Print_Note (Note : String) is
      Note_Buf : Dev_Note;
   begin
      Zero_Pad (Note_Buf, Note);
      UART.Put_String ("Note : ");
      Put_Z_String (Note_Buf);
      UART.Put_Char (ASCII.LF);
   end Print_Note;

   procedure Emit_Report
     (Fatal       : Boolean;
      Code        : String;
      Caller_Addr : Unsigned_64;
      Kind        : Arg_Kind;
      Int_Arg     : Unsigned_64;
      Str_Arg     : String;
      Note        : String)
   is
      Code_Buf : Event_Code;
   begin
      Zero_Pad (Code_Buf, Code);

      UART.Put_Char (ASCII.LF);
      if Fatal then
         UART.Put_String ("=== KERNEL PANIC ===" & ASCII.LF);
      else
         UART.Put_String ("=== KERNEL FROWN ===" & ASCII.LF);
      end if;

      UART.Put_String ("Code : ");
      Put_Z_String (Code_Buf);
      UART.Put_Char (ASCII.LF);

      UART.Put_String ("Func : ");
      Print_Func_From_Addr (Caller_Addr);
      UART.Put_Char (ASCII.LF);

      UART.Put_String ("Arg  : ");
      case Kind is
         when Kind_Int =>
            UART.Put_Hex (Int_Arg);
         when Kind_Str =>
            UART.Put_String (Str_Arg);
      end case;
      UART.Put_Char (ASCII.LF);

      if Note'Length > 0 then
         Print_Note (Note);
      end if;

      if Fatal then
         UART.Put_String ("System halted." & ASCII.LF);
      else
         UART.Put_String ("Press any key to continue..." & ASCII.LF);
         UART.Flush_RX;
         declare
            Key : constant Character := UART.Get_Char;
            pragma Unreferenced (Key);
         begin
            null;
         end;
         UART.Put_String ("=== END FROWN ===" & ASCII.LF);
      end if;
   end Emit_Report;

   procedure Halt with No_Return;

   procedure Halt is
   begin
      Asm ("msr daifset, #0xf", Volatile => True);
      loop
         Asm ("wfi", Volatile => True);
      end loop;
   end Halt;

   procedure Frown
     (Code : String;
      Arg  : Unsigned_64;
      Note : String := "")
   is
      Caller_LR  : Unsigned_64;
      Saved_DAIF : Unsigned_64;
   begin
      Asm ("mov %0, x30",
           Outputs  => Unsigned_64'Asm_Output ("=r", Caller_LR),
           Volatile => True);
      Asm ("mrs %0, daif",
           Outputs  => Unsigned_64'Asm_Output ("=r", Saved_DAIF),
           Volatile => True);
      Asm ("msr daifset, #0xf", Volatile => True);

      Emit_Report (False, Code, Caller_LR - 4, Kind_Int, Arg, "", Note);

      Asm ("msr daif, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Saved_DAIF),
           Volatile => True);
   end Frown;

   procedure Frown
     (Code : String;
      Arg  : String;
      Note : String := "")
   is
      Caller_LR  : Unsigned_64;
      Saved_DAIF : Unsigned_64;
   begin
      Asm ("mov %0, x30",
           Outputs  => Unsigned_64'Asm_Output ("=r", Caller_LR),
           Volatile => True);
      Asm ("mrs %0, daif",
           Outputs  => Unsigned_64'Asm_Output ("=r", Saved_DAIF),
           Volatile => True);
      Asm ("msr daifset, #0xf", Volatile => True);

      Emit_Report (False, Code, Caller_LR - 4, Kind_Str, 0, Arg, Note);

      Asm ("msr daif, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Saved_DAIF),
           Volatile => True);
   end Frown;

   procedure Panic
     (Code : String;
      Arg  : Unsigned_64;
      Note : String := "")
   is
      Caller_LR : Unsigned_64;
   begin
      Asm ("mov %0, x30",
           Outputs  => Unsigned_64'Asm_Output ("=r", Caller_LR),
           Volatile => True);
      Asm ("msr daifset, #0xf", Volatile => True);

      Emit_Report (True, Code, Caller_LR - 4, Kind_Int, Arg, "", Note);
      Halt;
   end Panic;

   procedure Panic
     (Code : String;
      Arg  : String;
      Note : String := "")
   is
      Caller_LR : Unsigned_64;
   begin
      Asm ("mov %0, x30",
           Outputs  => Unsigned_64'Asm_Output ("=r", Caller_LR),
           Volatile => True);
      Asm ("msr daifset, #0xf", Volatile => True);

      Emit_Report (True, Code, Caller_LR - 4, Kind_Str, 0, Arg, Note);
      Halt;
   end Panic;
end Diagnostics;
