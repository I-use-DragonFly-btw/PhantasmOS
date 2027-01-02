with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;
with PCB;
with Signals;
with GIC;
with Symbols;
with Timer;
with UART;
with Per_CPU;
with SWKT;
with SWKT_FP;

package body Exceptions is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;
   use type System.Address;

   procedure Put_Hex_N (Value : Unsigned_64; Nibbles : Positive) is
      Hex_Digits : constant array (0 .. 15) of Character := "0123456789ABCDEF";
      Nibble     : Natural;
   begin
      UART.Put_String ("0x");
      for I in reverse 0 .. Nibbles - 1 loop
         Nibble := Natural (Shift_Right (Value, I * 4) and 16#F#);
         UART.Put_Char (Hex_Digits (Nibble));
      end loop;
   end Put_Hex_N;

   procedure Put_Fault_Symbol (Addr : Unsigned_64) is
      Name_Addr : constant System.Address := Symbols.Lookup (Addr);
      Idx       : Storage_Offset := 0;
   begin
      if Name_Addr = System.Null_Address then
         UART.Put_String ("<unknown>");
         return;
      end if;

      loop
         declare
            C : Character
              with Import,
                   Volatile,
                   Address => Name_Addr + Idx;
         begin
            exit when C = ASCII.NUL;
            UART.Put_Char (C);
            Idx := Idx + 1;
         end;
      end loop;

      if Idx = 0 then
         UART.Put_String ("<unknown>");
      end if;
   end Put_Fault_Symbol;

   procedure Put_EC_Name (EC : Unsigned_32) is
   begin
      case EC is
         when 16#00# =>
            UART.Put_String ("Unknown exception reason; hardware did not classify the fault syndrome");
         when 16#01# =>
            UART.Put_String ("Trapped WFI/WFE instruction; wait instruction was blocked by control registers");
         when 16#07# =>
            UART.Put_String ("Trapped SIMD/FP access; unit is disabled or blocked by CPACR_EL1 or CPTR_ELx");
         when 16#0E# =>
            UART.Put_String ("Illegal execution state; PSTATE.IL was set during an invalid transition or return");
         when 16#11# =>
            UART.Put_String ("Supervisor Call from AArch32; software requested a synchronous EL1 service");
         when 16#15# =>
            UART.Put_String ("Supervisor Call from AArch64; software requested a synchronous EL1 service");
         when 16#18# =>
            UART.Put_String ("Trapped MSR/MRS/system instruction; register access was blocked or invalid");
         when 16#20# =>
            UART.Put_String ("Instruction abort from lower EL; fetch failed across an exception level boundary");
         when 16#21# =>
            UART.Put_String ("Instruction abort from same EL; fetch failed at the active exception level");
         when 16#22# =>
            UART.Put_String ("PC alignment fault; program counter violated the required 4-byte alignment");
         when 16#24# =>
            UART.Put_String ("Data abort from lower EL; memory access failed across an exception level boundary");
         when 16#25# =>
            UART.Put_String ("Data abort from same EL; memory access failed at the active exception level");
         when 16#26# =>
            UART.Put_String ("SP alignment fault; stack pointer violated the required 16-byte alignment");
         when 16#28# =>
            UART.Put_String ("Trapped FP exception in AArch32; arithmetic fault escalated synchronously");
         when 16#2C# =>
            UART.Put_String ("Trapped FP exception in AArch64; arithmetic fault escalated synchronously");
         when 16#2F# =>
            UART.Put_String ("SError interrupt; external or uncorrectable system error reported by hardware");
         when 16#30# =>
            UART.Put_String ("Breakpoint from lower EL; debug hardware matched a fetched instruction address");
         when 16#31# =>
            UART.Put_String ("Breakpoint from same EL; debug hardware matched a fetched instruction address");
         when 16#32# =>
            UART.Put_String ("Software step from lower EL; execution paused after stepping one instruction");
         when 16#33# =>
            UART.Put_String ("Software step from same EL; execution paused after stepping one instruction");
         when 16#34# =>
            UART.Put_String ("Watchpoint from lower EL; debug hardware matched a data memory access");
         when 16#35# =>
            UART.Put_String ("Watchpoint from same EL; debug hardware matched a data memory access");
         when 16#38# =>
            UART.Put_String ("BKPT instruction in AArch32; execution hit an explicit software breakpoint");
         when 16#3C# =>
            UART.Put_String ("BRK instruction in AArch64; execution hit an explicit software breakpoint");
         when others =>
            UART.Put_String ("Unrecognized or reserved EC; inspect the raw code in the ARMv8 manual");
      end case;
   end Put_EC_Name;

   procedure Put_FSC_Name (FSC : Unsigned_32) is
   begin
      case FSC is
         when 16#00# =>
            UART.Put_String ("Address size fault at level 0; base table address exceeds physical width");
         when 16#01# =>
            UART.Put_String ("Address size fault at level 1; descriptor address exceeds physical width");
         when 16#02# =>
            UART.Put_String ("Address size fault at level 2; descriptor address exceeds physical width");
         when 16#03# =>
            UART.Put_String ("Address size fault at level 3; page address exceeds physical width");
         when 16#04# =>
            UART.Put_String ("Translation fault at level 0; root entry is invalid or address is unmapped");
         when 16#05# =>
            UART.Put_String ("Translation fault at level 1; table or block descriptor is invalid");
         when 16#06# =>
            UART.Put_String ("Translation fault at level 2; table or block descriptor is invalid");
         when 16#07# =>
            UART.Put_String ("Translation fault at level 3; target page descriptor is invalid or unmapped");
         when 16#09# =>
            UART.Put_String ("Access flag fault at level 1; descriptor has its AF bit cleared");
         when 16#0A# =>
            UART.Put_String ("Access flag fault at level 2; descriptor has its AF bit cleared");
         when 16#0B# =>
            UART.Put_String ("Access flag fault at level 3; page descriptor has its AF bit cleared");
         when 16#0D# =>
            UART.Put_String ("Permission fault at level 1; access violates descriptor rights");
         when 16#0E# =>
            UART.Put_String ("Permission fault at level 2; access violates descriptor rights");
         when 16#0F# =>
            UART.Put_String ("Permission fault at level 3; access violates page rights");
         when 16#10# =>
            UART.Put_String ("Synchronous external abort; memory system failed outside a table walk");
         when 16#14# =>
            UART.Put_String ("External abort on level 0 walk; fetching the root descriptor failed");
         when 16#15# =>
            UART.Put_String ("External abort on level 1 walk; fetching the level 1 descriptor failed");
         when 16#16# =>
            UART.Put_String ("External abort on level 2 walk; fetching the level 2 descriptor failed");
         when 16#17# =>
            UART.Put_String ("External abort on level 3 walk; fetching the level 3 page descriptor failed");
         when 16#21# =>
            UART.Put_String ("Alignment fault; access violated alignment or device-memory rules");
         when 16#30# =>
            UART.Put_String ("TLB conflict abort; multiple overlapping entries matched the address");
         when others =>
            UART.Put_String ("Unrecognized FSC; inspect the raw code in the ARMv8 manual");
      end case;
   end Put_FSC_Name;

   procedure Decode_ISS (EC : Unsigned_32; ISS : Unsigned_32) is
      FSC   : constant Unsigned_32 := ISS and 16#3F#;
      FnV   : constant Boolean     := (Shift_Right (ISS, 10) and 1) /= 0;
      CM    : constant Boolean     := (Shift_Right (ISS, 8) and 1) /= 0;
      WnR   : constant Boolean     := (Shift_Right (ISS, 6) and 1) /= 0;
      Imm16 : constant Unsigned_32 := ISS and 16#FFFF#;
   begin
      case EC is
         when 16#20# | 16#21# =>
            UART.Put_String ("IFSC   : ");
            Put_Hex_N (Unsigned_64 (FSC), 2);
            UART.Put_String (" (");
            Put_FSC_Name (FSC);
            UART.Put_Char (')');
            UART.Put_Char (ASCII.LF);
            if FnV then
               UART.Put_String
                 ("FAR    : not valid; fault address register is unusable (FnV=1)" & ASCII.LF);
            end if;

         when 16#24# | 16#25# =>
            UART.Put_String ("DFSC   : ");
            Put_Hex_N (Unsigned_64 (FSC), 2);
            UART.Put_String (" (");
            Put_FSC_Name (FSC);
            UART.Put_Char (')');
            UART.Put_Char (ASCII.LF);

            UART.Put_String ("Access : ");
            if CM then
               UART.Put_String ("Cache maintenance");
            elsif WnR then
               UART.Put_String ("Write");
            else
               UART.Put_String ("Read");
            end if;
            UART.Put_Char (ASCII.LF);

            if FnV then
               UART.Put_String
                 ("FAR    : not valid; fault address register is unusable (FnV=1)" & ASCII.LF);
            end if;

         when 16#15# | 16#3C# =>
            UART.Put_String ("Imm16  : ");
            Put_Hex_N (Unsigned_64 (Imm16), 4);
            UART.Put_Char (ASCII.LF);

         when others =>
            null;
      end case;
   end Decode_ISS;

   In_Fatal_Sync : Boolean := False;

   procedure Handle_Sync_Exception
     (ESR  : Unsigned_64;
      ELR  : Unsigned_64;
      FAR  : Unsigned_64;
      SPSR : Unsigned_64)
   is
      EC  : constant Unsigned_32 := Unsigned_32 (Shift_Right (ESR, 26) and 16#3F#);
      IL  : constant Boolean     := (Shift_Right (ESR, 25) and 1) /= 0;
      ISS : constant Unsigned_32 := Unsigned_32 (ESR and 16#01FF_FFFF#);
   begin
      Asm ("msr daifset, #0xf", Volatile => True);

      if In_Fatal_Sync then
         UART.Put_String ("<nested sync fault>" & ASCII.LF);
         loop
            Asm ("wfi", Volatile => True);
         end loop;
      end if;
      In_Fatal_Sync := True;

      UART.Put_String (ASCII.LF & "=== SYNC EXCEPTION ===" & ASCII.LF);
      UART.Put_String ("ESR_EL1 : "); UART.Put_Hex (ESR);  UART.Put_Char (ASCII.LF);
      UART.Put_String ("ELR_EL1 : "); UART.Put_Hex (ELR);  UART.Put_Char (ASCII.LF);
      UART.Put_String ("FAR_EL1 : "); UART.Put_Hex (FAR);  UART.Put_Char (ASCII.LF);
      UART.Put_String ("SPSR_EL1: "); UART.Put_Hex (SPSR); UART.Put_Char (ASCII.LF);

      UART.Put_String ("EC     : ");
      Put_Hex_N (Unsigned_64 (EC), 2);
      UART.Put_String (" (");
      Put_EC_Name (EC);
      UART.Put_Char (')');
      UART.Put_Char (ASCII.LF);

      UART.Put_String ("IL     : ");
      if IL then
         UART.Put_String ("32-bit");
      else
         UART.Put_String ("16-bit");
      end if;
      UART.Put_Char (ASCII.LF);

      UART.Put_String ("ISS    : ");
      Put_Hex_N (Unsigned_64 (ISS), 7);
      UART.Put_Char (ASCII.LF);

      Decode_ISS (EC, ISS);

      UART.Put_String ("Func   : ");
      Put_Fault_Symbol (ELR);
      UART.Put_Char (ASCII.LF);

      loop
         Asm ("wfi", Volatile => True);
      end loop;
   end Handle_Sync_Exception;
   
   
   procedure Handle_EL0_Fault
     (ESR  : Unsigned_64;
      ELR  : Unsigned_64;
      FAR  : Unsigned_64;
      SPSR : Unsigned_64)
     with Export,
          Convention    => C,
          External_Name => "handle_el0_fault";

   procedure Handle_EL0_Fault
     (ESR  : Unsigned_64;
      ELR  : Unsigned_64;
      FAR  : Unsigned_64;
      SPSR : Unsigned_64)
   is
      EC        : constant Unsigned_32 :=
        Unsigned_32 (Shift_Right (ESR, 26) and 16#3F#);
      Proc_Addr : constant System.Address :=
        PCB.Get_Current (Natural (SWKT.Current_CPU));
      Sig       : Unsigned_32;
      Val       : Unsigned_64;
   begin
      if Proc_Addr = System.Null_Address then
         Handle_Sync_Exception (ESR, ELR, FAR, SPSR);
         return;
      end if;

      case EC is
         when 16#20# | 16#22# | 16#24# | 16#26# =>
            Sig := Signals.SIGMEMV;
            Val := FAR;
         when 16#07# | 16#28# | 16#2C# =>
            Sig := Signals.SIGINVFPI;
            Val := ELR;
         when 16#00# | 16#0E# | 16#18# =>
            Sig := Signals.SIGINVI;
            Val := ELR;
         when others =>
            Handle_Sync_Exception (ESR, ELR, FAR, SPSR);
            return;
      end case;

      declare
         P : PCB.Process_Control_Block
           with Import, Address => Proc_Addr;
      begin
         if PCB.Sys_Sigqueue_Impl (P.PID, Unsigned_64 (Sig), Val) /= 0 then
            PCB.Sys_Exit_Impl (Proc_Addr, -Integer_64 (Sig));
         end if;
      end;
   end Handle_EL0_Fault;
   
   
   procedure Handle_IRQ is
      IAR        : constant Unsigned_32 := GIC.Acknowledge_IRQ;
      INTID      : constant Unsigned_32 := IAR and 16#3FF#;
      SWKT_Ready : constant Boolean     :=
        Per_CPU.Current_CPU_Addr /= System.Null_Address;
   begin
      if INTID >= 1020 then
         return; -- Spurious interrupt
      end if;

      if SWKT_Ready then
         SWKT.Enter_IRQ;
      end if;

      if INTID = Timer.Timer_INTID then
         Timer.Handle_Tick;
      elsif INTID = Unsigned_32 (UART.UART0_INTID) then
         UART.On_RX_IRQ;
      end if;

      GIC.End_IRQ (IAR);

      if SWKT_Ready then
         if INTID = Timer.Timer_INTID then
            SWKT.On_Timer_IRQ;
         elsif INTID = Unsigned_32 (Per_CPU.IPI_SGI_ID) then
            SWKT.On_IPI_IRQ;
         end if;

         SWKT.Exit_IRQ;
      end if;
   end Handle_IRQ;
end Exceptions;
