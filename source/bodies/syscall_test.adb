with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;
with Heap;
with MMU;
with PCB;
with Signals;
with SWKT;
with SWKT_Atomics;
with SWKT_Types;
with UART;
with VFS;

package body Syscall_Test is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;
   use type System.Address;

   Page_Size       : constant Unsigned_64 := 16#1000#;
   Kernel_VA_Base  : constant Unsigned_64 := 16#FFFF_FFFC_0000_0000#;
   VA_Limit        : constant Unsigned_64 := Shift_Left (1, 34); -- 0x4_0000_0000
   
   Test_Code_VA    : constant Unsigned_64 := 16#0000_0000_0020_0000#;
   Test_Code1_VA   : constant Unsigned_64 := Test_Code_VA + Page_Size;
   Test_Aux_VA     : constant Unsigned_64 := Test_Code_VA + 2 * Page_Size;
   Test_Stack_Base : constant Unsigned_64 := 16#0000_0000_7F00_0000#;
   Test_Stack_Top  : constant Unsigned_64 := Test_Stack_Base + Page_Size;

   Exec_Img_Off    : constant Unsigned_64 := 16#0C00#;
   Exec_Img_VA     : constant Unsigned_64 := Test_Aux_VA + Exec_Img_Off;
   Exec_Str_Off    : constant Unsigned_64 := 16#0100#;
   Exec_Max_Bytes  : constant Unsigned_64 := 16#0400#;

   Sys_Fork        : constant Unsigned_32 := 16#00#;
   Sys_Exec        : constant Unsigned_32 := 16#01#;
   Sys_Exit        : constant Unsigned_32 := 16#06#;
   Sys_Getpid      : constant Unsigned_32 := 16#08#;
   Sys_Sig         : constant Unsigned_32 := 16#0A#;
   Sys_Sigreg      : constant Unsigned_32 := 16#0C#;
   Sys_Sigret      : constant Unsigned_32 := 16#0D#;
   Sys_Sigqueue    : constant Unsigned_32 := 16#0E#;
   Sys_Wait        : constant Unsigned_32 := 16#0F#;
   Sys_Open        : constant Unsigned_32 := 16#10#;
   Sys_Chattrs     : constant Unsigned_32 := 16#23#;
   Sys_Read        : constant Unsigned_32 := 16#11#;
   Sys_Write       : constant Unsigned_32 := 16#12#;
   Sys_Close       : constant Unsigned_32 := 16#13#;
   Sys_Dup         : constant Unsigned_32 := 16#15#;
   Sys_Dedup       : constant Unsigned_32 := 16#16#;
   Sys_Setheap     : constant Unsigned_32 := 16#30#;
   Sys_Spxpipe     : constant Unsigned_32 := 16#32#;
   Sys_Dpxpipe     : constant Unsigned_32 := 16#33#;
   Sys_Lpbpipe     : constant Unsigned_32 := 16#34#;

   Heap_Magic_Par  : constant Unsigned_64 := 16#1122_3344_5566_7788#;
   Heap_Magic_Chd  : constant Unsigned_64 := 16#DEAD_BEEF_CAFE_BABE#;
   Exec_Magic_Arg  : constant Unsigned_64 := 16#0000_0000_1234_ABCD#;
   Sig_Magic_Val   : constant Unsigned_64 := 16#CAFE_1234_5678_BEEF#;
   Pipe_Magic_A    : constant Unsigned_64 := 16#4150_4950_5F42_504C#;
   Pipe_Magic_B    : constant Unsigned_64 := 16#3258_5053_4550_4950#;
   Pipe_Magic_C    : constant Unsigned_64 := 16#4350_495F_4550_4950#;

   --  Heap scratch offsets (relative to x20 = PCB.Default_Brk_Base)
   Off_FDs_Pair    : constant Unsigned_32 := 16#40#; -- 16 bytes
   Off_Pipe_Wr     : constant Unsigned_32 := 16#50#; -- 8 bytes
   Off_Pipe_Rd     : constant Unsigned_32 := 16#58#; -- 8 bytes
   Off_IPC_Pair    : constant Unsigned_32 := 16#60#; -- 16 bytes

   Sig_Kill        : constant Unsigned_32 := Signals.SIGKILL; -- 0 (uncatchable, terminates)
   Sig_Stop        : constant Unsigned_32 := Signals.SIGSTOP; -- 1 (uncatchable, stops)
   Sig_Ret         : constant Unsigned_32 := Signals.SIGRET;  -- 2 (uncatchable, resumes)
   Sig_Memv        : constant Unsigned_32 := Signals.SIGMEMV; -- 6 (catchable, data/insn abort)
   Sig_Invi        : constant Unsigned_32 := Signals.SIGINVI; -- 10 (catchable)
   Sig_Pwr         : constant Unsigned_32 := Signals.SIGPWR;  -- 12 (catchable)
   Sig_Succ        : constant Unsigned_32 := Signals.SIGSUCC; -- 13 (Act_Ignore)

   procedure Enter_EL0
     (Entry_PC : Unsigned_64;
      User_SP  : Unsigned_64;
      Arg      : Unsigned_64)
     with Import,
          Convention    => C,
          External_Name => "enter_el0";

   subtype Reg_Index is Natural range 0 .. 31;

   Cond_EQ : constant Unsigned_32 := 0;
   Cond_NE : constant Unsigned_32 := 1;

   type Asm_Buf is record
      Host_Base   : Unsigned_64;
      Host_Base_1 : Unsigned_64; -- optional 2nd 4K page (contiguous in EL0 VA)
      User_Base   : Unsigned_64;
      Code_Idx    : Unsigned_64;
      Code_Limit  : Unsigned_64;
      Str_Off     : Unsigned_64;
      Str_Limit   : Unsigned_64;
      Overflow    : Boolean;
   end record;

   procedure Zero_Page (Base : Unsigned_64) is
      type U64_Page is array (0 .. 511) of Unsigned_64;
      P : U64_Page
        with Import, Address => To_Address (Integer_Address (Base));
   begin
      for I in P'Range loop
         P (I) := 0;
      end loop;
   end Zero_Page;

   function Insn_Host_Addr (Buf : Asm_Buf; Idx : Unsigned_64) return Unsigned_64 is
      Off : constant Unsigned_64 := Idx * 4;
   begin
      if Off < Page_Size then
         return Buf.Host_Base + Off;
      else
         return Buf.Host_Base_1 + (Off - Page_Size);
      end if;
   end Insn_Host_Addr;

   procedure Write_Insn (Buf : in out Asm_Buf; Idx : Unsigned_64; Word : Unsigned_32) is
      Slot : Unsigned_32
        with Import, Address => To_Address (Integer_Address (Insn_Host_Addr (Buf, Idx)));
   begin
      Slot := Word;
   end Write_Insn;

   function Read_Insn (Buf : Asm_Buf; Idx : Unsigned_64) return Unsigned_32 is
      Slot : Unsigned_32
        with Import, Address => To_Address (Integer_Address (Insn_Host_Addr (Buf, Idx)));
   begin
      return Slot;
   end Read_Insn;

   procedure Emit (Buf : in out Asm_Buf; Word : Unsigned_32) is
   begin
      if Buf.Code_Idx >= Buf.Code_Limit then
         Buf.Overflow := True;
         return;
      end if;
      Write_Insn (Buf, Buf.Code_Idx, Word);
      Buf.Code_Idx := Buf.Code_Idx + 1;
   end Emit;

   procedure Emit_Str
     (Buf  : in out Asm_Buf;
      Text : String;
      VA   : out Unsigned_64;
      Len  : out Unsigned_64)
   is
   begin
      VA  := Buf.User_Base + Buf.Str_Off;
      Len := Unsigned_64 (Text'Length);
      if Buf.Str_Off + Len > Buf.Str_Limit then
         Buf.Overflow := True;
         return;
      end if;

      for I in Text'Range loop
         declare
            B : Unsigned_8
              with Import,
                   Address => To_Address (Integer_Address (Buf.Host_Base + Buf.Str_Off));
         begin
            B := Unsigned_8 (Character'Pos (Text (I)));
         end;
         Buf.Str_Off := Buf.Str_Off + 1;
      end loop;
   end Emit_Str;

   procedure Emit_MOVZ (Buf : in out Asm_Buf; Rd : Reg_Index; Imm16 : Unsigned_32; HW : Natural) is
   begin
      Emit (Buf, 16#D280_0000# or Shift_Left (Unsigned_32 (HW), 21)
                 or Shift_Left (Imm16 and 16#FFFF#, 5) or Unsigned_32 (Rd));
   end Emit_MOVZ;

   procedure Emit_MOVK (Buf : in out Asm_Buf; Rd : Reg_Index; Imm16 : Unsigned_32; HW : Natural) is
   begin
      Emit (Buf, 16#F280_0000# or Shift_Left (Unsigned_32 (HW), 21)
                 or Shift_Left (Imm16 and 16#FFFF#, 5) or Unsigned_32 (Rd));
   end Emit_MOVK;

   procedure Emit_MOV_Reg (Buf : in out Asm_Buf; Rd, Rm : Reg_Index) is
   begin
      Emit (Buf, 16#AA00_03E0# or Shift_Left (Unsigned_32 (Rm), 16) or Unsigned_32 (Rd));
   end Emit_MOV_Reg;

   procedure Emit_Load_U64 (Buf : in out Asm_Buf; Rd : Reg_Index; Val : Unsigned_64) is
      W0 : constant Unsigned_32 := Unsigned_32 (Val and 16#FFFF#);
      W1 : constant Unsigned_32 := Unsigned_32 (Shift_Right (Val, 16) and 16#FFFF#);
      W2 : constant Unsigned_32 := Unsigned_32 (Shift_Right (Val, 32) and 16#FFFF#);
      W3 : constant Unsigned_32 := Unsigned_32 (Shift_Right (Val, 48) and 16#FFFF#);
   begin
      Emit_MOVZ (Buf, Rd, W0, 0);
      if W1 /= 0 then Emit_MOVK (Buf, Rd, W1, 1); end if;
      if W2 /= 0 then Emit_MOVK (Buf, Rd, W2, 2); end if;
      if W3 /= 0 then Emit_MOVK (Buf, Rd, W3, 3); end if;
   end Emit_Load_U64;

   procedure Emit_ADD_Imm (Buf : in out Asm_Buf; Rd, Rn : Reg_Index; Imm12 : Unsigned_32) is
   begin
      Emit (Buf, 16#9100_0000# or Shift_Left (Imm12 and 16#FFF#, 10)
                 or Shift_Left (Unsigned_32 (Rn), 5) or Unsigned_32 (Rd));
   end Emit_ADD_Imm;

   procedure Emit_SUBS_Imm (Buf : in out Asm_Buf; Rd, Rn : Reg_Index; Imm12 : Unsigned_32) is
   begin
      Emit (Buf, 16#F100_0000# or Shift_Left (Imm12 and 16#FFF#, 10)
                 or Shift_Left (Unsigned_32 (Rn), 5) or Unsigned_32 (Rd));
   end Emit_SUBS_Imm;

   procedure Emit_CMP_Reg (Buf : in out Asm_Buf; Rn, Rm : Reg_Index) is
   begin
      Emit (Buf, 16#EB00_001F# or Shift_Left (Unsigned_32 (Rm), 16)
                 or Shift_Left (Unsigned_32 (Rn), 5));
   end Emit_CMP_Reg;

   procedure Emit_CMN_Imm (Buf : in out Asm_Buf; Rn : Reg_Index; Imm12 : Unsigned_32) is
   begin
      Emit (Buf, 16#B100_001F# or Shift_Left (Imm12 and 16#FFF#, 10)
                 or Shift_Left (Unsigned_32 (Rn), 5));
   end Emit_CMN_Imm;

   procedure Emit_STR_U64 (Buf : in out Asm_Buf; Rt, Rn : Reg_Index; Off8 : Unsigned_32 := 0) is
   begin
      Emit (Buf, 16#F900_0000# or Shift_Left ((Off8 / 8) and 16#FFF#, 10)
                 or Shift_Left (Unsigned_32 (Rn), 5) or Unsigned_32 (Rt));
   end Emit_STR_U64;

   procedure Emit_LDR_U64 (Buf : in out Asm_Buf; Rt, Rn : Reg_Index; Off8 : Unsigned_32 := 0) is
   begin
      Emit (Buf, 16#F940_0000# or Shift_Left ((Off8 / 8) and 16#FFF#, 10)
                 or Shift_Left (Unsigned_32 (Rn), 5) or Unsigned_32 (Rt));
   end Emit_LDR_U64;

   procedure Emit_SVC (Buf : in out Asm_Buf) is
   begin
      Emit (Buf, 16#D400_0001#);
   end Emit_SVC;

   procedure Emit_B_Here (Buf : in out Asm_Buf) is
   begin
      Emit (Buf, 16#1400_0000#);
   end Emit_B_Here;

   function Emit_B (Buf : in out Asm_Buf) return Unsigned_64 is
      Slot : constant Unsigned_64 := Buf.Code_Idx;
   begin
      Emit (Buf, 16#1400_0000#);
      return Slot;
   end Emit_B;

   function Emit_B_Cond (Buf : in out Asm_Buf; Cond : Unsigned_32) return Unsigned_64 is
      Slot : constant Unsigned_64 := Buf.Code_Idx;
   begin
      Emit (Buf, 16#5400_0000# or (Cond and 16#F#));
      return Slot;
   end Emit_B_Cond;

   function Emit_CBZ (Buf : in out Asm_Buf; Rt : Reg_Index) return Unsigned_64 is
      Slot : constant Unsigned_64 := Buf.Code_Idx;
   begin
      Emit (Buf, 16#B400_0000# or Unsigned_32 (Rt));
      return Slot;
   end Emit_CBZ;

   function Emit_CBNZ (Buf : in out Asm_Buf; Rt : Reg_Index) return Unsigned_64 is
      Slot : constant Unsigned_64 := Buf.Code_Idx;
   begin
      Emit (Buf, 16#B500_0000# or Unsigned_32 (Rt));
      return Slot;
   end Emit_CBNZ;

   procedure Patch_B (Buf : in out Asm_Buf; Slot, Target : Unsigned_64) is
      Diff : constant Integer     := Integer (Target) - Integer (Slot);
      Imm  : constant Unsigned_32 := Unsigned_32'Mod (Diff) and 16#03FF_FFFF#;
      Word : constant Unsigned_32 := Read_Insn (Buf, Slot) and 16#FC00_0000#;
   begin
      Write_Insn (Buf, Slot, Word or Imm);
   end Patch_B;

   procedure Patch_Cond (Buf : in out Asm_Buf; Slot, Target : Unsigned_64) is
      Diff : constant Integer     := Integer (Target) - Integer (Slot);
      Imm  : constant Unsigned_32 := Unsigned_32'Mod (Diff) and 16#0007_FFFF#;
      Word : constant Unsigned_32 := Read_Insn (Buf, Slot) and not 16#00FF_FFE0#;
   begin
      Write_Insn (Buf, Slot, Word or Shift_Left (Imm, 5));
   end Patch_Cond;

   procedure Emit_Syscall (Buf : in out Asm_Buf; Num : Unsigned_32) is
   begin
      Emit_MOVZ (Buf, 8, Num, 0);
      Emit_SVC (Buf);
   end Emit_Syscall;

   procedure Emit_Write_Const
     (Buf     : in out Asm_Buf;
      FD      : Unsigned_32;
      Str_VA  : Unsigned_64;
      Str_Len : Unsigned_64)
   is
   begin
      Emit_MOVZ (Buf, 0, FD, 0);
      Emit_Load_U64 (Buf, 1, Str_VA);
      Emit_Load_U64 (Buf, 2, Str_Len);
      Emit_Syscall (Buf, Sys_Write);
   end Emit_Write_Const;

   procedure Expect_Neg1 (Buf : in out Asm_Buf) is
      Ok_Br : Unsigned_64;
   begin
      Emit_CMN_Imm (Buf, 0, 1);
      Ok_Br := Emit_B_Cond (Buf, Cond_EQ);
      Emit_ADD_Imm (Buf, 23, 23, 1);
      Patch_Cond (Buf, Ok_Br, Buf.Code_Idx);
   end Expect_Neg1;

   procedure Expect_Zero (Buf : in out Asm_Buf) is
      Ok_Br : Unsigned_64;
   begin
      Ok_Br := Emit_CBZ (Buf, 0);
      Emit_ADD_Imm (Buf, 23, 23, 1);
      Patch_Cond (Buf, Ok_Br, Buf.Code_Idx);
   end Expect_Zero;

   procedure Expect_Ne_Zero (Buf : in out Asm_Buf; Reg : Reg_Index) is
      Ok_Br : Unsigned_64;
   begin
      Ok_Br := Emit_CBNZ (Buf, Reg);
      Emit_ADD_Imm (Buf, 23, 23, 1);
      Patch_Cond (Buf, Ok_Br, Buf.Code_Idx);
   end Expect_Ne_Zero;

   procedure Expect_Eq_Reg (Buf : in out Asm_Buf; Ra, Rb : Reg_Index) is
      Ok_Br : Unsigned_64;
   begin
      Emit_CMP_Reg (Buf, Ra, Rb);
      Ok_Br := Emit_B_Cond (Buf, Cond_EQ);
      Emit_ADD_Imm (Buf, 23, 23, 1);
      Patch_Cond (Buf, Ok_Br, Buf.Code_Idx);
   end Expect_Eq_Reg;

   procedure Expect_Ne_Reg (Buf : in out Asm_Buf; Ra, Rb : Reg_Index) is
      Ok_Br : Unsigned_64;
   begin
      Emit_CMP_Reg (Buf, Ra, Rb);
      Ok_Br := Emit_B_Cond (Buf, Cond_NE);
      Emit_ADD_Imm (Buf, 23, 23, 1);
      Patch_Cond (Buf, Ok_Br, Buf.Code_Idx);
   end Expect_Ne_Reg;

   procedure Expect_Eq_U64 (Buf : in out Asm_Buf; Reg : Reg_Index; Val : Unsigned_64) is
   begin
      Emit_Load_U64 (Buf, 3, Val);
      Expect_Eq_Reg (Buf, Reg, 3);
   end Expect_Eq_U64;

   procedure Emit_Report
     (Buf      : in out Asm_Buf;
      Pass_VA  : Unsigned_64;
      Pass_Len : Unsigned_64;
      Fail_VA  : Unsigned_64;
      Fail_Len : Unsigned_64)
   is
      Fail_Br : Unsigned_64;
      End_Br  : Unsigned_64;
   begin
      Fail_Br := Emit_CBNZ (Buf, 23);
      Emit_Write_Const (Buf, PCB.FD_Num_Dev_Out, Pass_VA, Pass_Len);
      End_Br := Emit_B (Buf);
      Patch_Cond (Buf, Fail_Br, Buf.Code_Idx);
      Emit_Write_Const (Buf, PCB.FD_Num_Dev_Out, Fail_VA, Fail_Len);
      Patch_B (Buf, End_Br, Buf.Code_Idx);
   end Emit_Report;

   procedure Build_Smoke_Image
     (Code0_Addr : Unsigned_64;
      Code1_Addr : Unsigned_64;
      Aux_Addr   : Unsigned_64;
      Ok         : out Boolean)
   is
      Main_Buf : Asm_Buf :=
        (Host_Base   => Code0_Addr,
         Host_Base_1 => Code1_Addr,
         User_Base   => Test_Code_VA,
         Code_Idx    => 0,
         Code_Limit  => (2 * Page_Size) / 4,
         Str_Off     => 0,
         Str_Limit   => 0,
         Overflow    => False);

      Str_Buf : Asm_Buf :=
        (Host_Base   => Aux_Addr,
         Host_Base_1 => 0,
         User_Base   => Test_Aux_VA,
         Code_Idx    => 0,
         Code_Limit  => 0,
         Str_Off     => 0,
         Str_Limit   => Exec_Img_Off,
         Overflow    => False);

      Exec_Buf : Asm_Buf :=
        (Host_Base   => Aux_Addr + Exec_Img_Off,
         Host_Base_1 => 0,
         User_Base   => PCB.Exec_Code_Base,
         Code_Idx    => 0,
         Code_Limit  => Exec_Str_Off / 4,
         Str_Off     => Exec_Str_Off,
         Str_Limit   => Exec_Max_Bytes,
         Overflow    => False);
         
      S_Start_VA, S_Start_Len         : Unsigned_64;
      S_Pout_VA, S_Pout_Len           : Unsigned_64;
      S_Derr_VA, S_Derr_Len           : Unsigned_64;
      S_Perr_VA, S_Perr_Len           : Unsigned_64;
      S_Wr_Pass_VA, S_Wr_Pass_Len     : Unsigned_64;
      S_Wr_Fail_VA, S_Wr_Fail_Len     : Unsigned_64;
      S_Pid_Pass_VA, S_Pid_Pass_Len   : Unsigned_64;
      S_Pid_Fail_VA, S_Pid_Fail_Len   : Unsigned_64;
      S_Heap_Pass_VA, S_Heap_Pass_Len : Unsigned_64;
      S_Heap_Fail_VA, S_Heap_Fail_Len : Unsigned_64;
      S_Sig_Pass_VA, S_Sig_Pass_Len   : Unsigned_64;
      S_Sig_Fail_VA, S_Sig_Fail_Len   : Unsigned_64;
      S_SigQ_Pass_VA, S_SigQ_Pass_Len : Unsigned_64;
      S_SigQ_Fail_VA, S_SigQ_Fail_Len : Unsigned_64;
      S_Cap0_Pass_VA, S_Cap0_Pass_Len : Unsigned_64;
      S_Cap0_Fail_VA, S_Cap0_Fail_Len : Unsigned_64;
      S_Memv_Pass_VA, S_Memv_Pass_Len : Unsigned_64;
      S_Memv_Fail_VA, S_Memv_Fail_Len : Unsigned_64;
      S_Lpb_Pass_VA, S_Lpb_Pass_Len   : Unsigned_64;
      S_Lpb_Fail_VA, S_Lpb_Fail_Len   : Unsigned_64;
      S_Spx_Pass_VA, S_Spx_Pass_Len   : Unsigned_64;
      S_Spx_Fail_VA, S_Spx_Fail_Len   : Unsigned_64;
      S_Dpx_Pass_VA, S_Dpx_Pass_Len   : Unsigned_64;
      S_Dpx_Fail_VA, S_Dpx_Fail_Len   : Unsigned_64;
      S_Dup_Pass_VA, S_Dup_Pass_Len   : Unsigned_64;
      S_Dup_Fail_VA, S_Dup_Fail_Len   : Unsigned_64;
      S_Cap1_Pass_VA, S_Cap1_Pass_Len : Unsigned_64;
      S_Cap1_Fail_VA, S_Cap1_Fail_Len : Unsigned_64;
      S_Chd_Pass_VA, S_Chd_Pass_Len   : Unsigned_64;
      S_Chd_Fail_VA, S_Chd_Fail_Len   : Unsigned_64;
      S_Par_Pass_VA, S_Par_Pass_Len   : Unsigned_64;
      S_Par_Fail_VA, S_Par_Fail_Len   : Unsigned_64;
      S_IPC_Pass_VA, S_IPC_Pass_Len   : Unsigned_64;
      S_IPC_Fail_VA, S_IPC_Fail_Len   : Unsigned_64;
      S_Stop_Pass_VA, S_Stop_Pass_Len : Unsigned_64;
      S_Stop_Fail_VA, S_Stop_Fail_Len : Unsigned_64;
      S_Wait_Pass_VA, S_Wait_Pass_Len : Unsigned_64;
      S_Wait_Fail_VA, S_Wait_Fail_Len : Unsigned_64;
      S_Fork_Fail_VA, S_Fork_Fail_Len : Unsigned_64;
      S_SigK_Fail_VA, S_SigK_Fail_Len : Unsigned_64;
      S_Exec_Fail_VA, S_Exec_Fail_Len : Unsigned_64;
      S_ExPath_VA, S_ExPath_Len       : Unsigned_64;
      S_ExLead_VA, S_ExLead_Len       : Unsigned_64;
      S_ExDir_VA, S_ExDir_Len         : Unsigned_64;
      S_ExMiss_VA, S_ExMiss_Len       : Unsigned_64;
      Exec_Pre_Fail_Br                : Unsigned_64;
      E_Pass_VA, E_Pass_Len           : Unsigned_64;
      E_Fail_VA, E_Fail_Len           : Unsigned_64;
      Exec_Img_Len                    : Unsigned_64;

      Skip_Handler_Br, Handler_VA, Cap_Handler_VA, Memv_Handler_VA : Unsigned_64;
      Cap_Skip_Br, Cap_Loop_Idx, Cap_Done_Br                       : Unsigned_64;
      Fork_Err_Br, Fork_Chd_Br, After_Fork_Br                      : Unsigned_64;
      Loop_Idx, Loop_Br                                            : Unsigned_64;
      E_Fail_Br, E_Exit_Br                                         : Unsigned_64;
      IPC_Fail_Br                                                  : Unsigned_64;
   begin
      Emit_Str (Str_Buf, "[SC] start" & ASCII.LF, S_Start_VA, S_Start_Len);
      Emit_Str (Str_Buf, "[SC] progout: ok" & ASCII.LF, S_Pout_VA, S_Pout_Len);
      Emit_Str (Str_Buf, "[SC] deverr: ok" & ASCII.LF, S_Derr_VA, S_Derr_Len);
      Emit_Str (Str_Buf, "[SC] progerr: ok" & ASCII.LF, S_Perr_VA, S_Perr_Len);
      Emit_Str (Str_Buf, "[SC] write: PASS" & ASCII.LF, S_Wr_Pass_VA, S_Wr_Pass_Len);
      Emit_Str (Str_Buf, "[SC] write: FAIL" & ASCII.LF, S_Wr_Fail_VA, S_Wr_Fail_Len);
      Emit_Str (Str_Buf, "[SC] getpid: PASS" & ASCII.LF, S_Pid_Pass_VA, S_Pid_Pass_Len);
      Emit_Str (Str_Buf, "[SC] getpid: FAIL" & ASCII.LF, S_Pid_Fail_VA, S_Pid_Fail_Len);
      Emit_Str (Str_Buf, "[SC] setheap: PASS" & ASCII.LF, S_Heap_Pass_VA, S_Heap_Pass_Len);
      Emit_Str (Str_Buf, "[SC] setheap: FAIL" & ASCII.LF, S_Heap_Fail_VA, S_Heap_Fail_Len);
      Emit_Str (Str_Buf, "[SC] sig-check: PASS" & ASCII.LF, S_Sig_Pass_VA, S_Sig_Pass_Len);
      Emit_Str (Str_Buf, "[SC] sig-check: FAIL" & ASCII.LF, S_Sig_Fail_VA, S_Sig_Fail_Len);
      Emit_Str (Str_Buf, "[SC] sigqueue/ret: PASS" & ASCII.LF, S_SigQ_Pass_VA, S_SigQ_Pass_Len);
      Emit_Str (Str_Buf, "[SC] sigqueue/ret: FAIL" & ASCII.LF, S_SigQ_Fail_VA, S_SigQ_Fail_Len);
      Emit_Str (Str_Buf, "[SC] sigq-cap-d0: PASS" & ASCII.LF, S_Cap0_Pass_VA, S_Cap0_Pass_Len);
      Emit_Str (Str_Buf, "[SC] sigq-cap-d0: FAIL" & ASCII.LF, S_Cap0_Fail_VA, S_Cap0_Fail_Len);
      Emit_Str (Str_Buf, "[SC] sigmemv: PASS" & ASCII.LF, S_Memv_Pass_VA, S_Memv_Pass_Len);
      Emit_Str (Str_Buf, "[SC] sigmemv: FAIL" & ASCII.LF, S_Memv_Fail_VA, S_Memv_Fail_Len);
      Emit_Str (Str_Buf, "[SC] lpbpipe: PASS" & ASCII.LF, S_Lpb_Pass_VA, S_Lpb_Pass_Len);
      Emit_Str (Str_Buf, "[SC] lpbpipe: FAIL" & ASCII.LF, S_Lpb_Fail_VA, S_Lpb_Fail_Len);
      Emit_Str (Str_Buf, "[SC] spxpipe: PASS" & ASCII.LF, S_Spx_Pass_VA, S_Spx_Pass_Len);
      Emit_Str (Str_Buf, "[SC] spxpipe: FAIL" & ASCII.LF, S_Spx_Fail_VA, S_Spx_Fail_Len);
      Emit_Str (Str_Buf, "[SC] dpxpipe: PASS" & ASCII.LF, S_Dpx_Pass_VA, S_Dpx_Pass_Len);
      Emit_Str (Str_Buf, "[SC] dpxpipe: FAIL" & ASCII.LF, S_Dpx_Fail_VA, S_Dpx_Fail_Len);
      Emit_Str (Str_Buf, "[SC] dup/dedup: PASS" & ASCII.LF, S_Dup_Pass_VA, S_Dup_Pass_Len);
      Emit_Str (Str_Buf, "[SC] dup/dedup: FAIL" & ASCII.LF, S_Dup_Fail_VA, S_Dup_Fail_Len);
      Emit_Str (Str_Buf, "[SC] sigq-cap-d1: PASS" & ASCII.LF, S_Cap1_Pass_VA, S_Cap1_Pass_Len);
      Emit_Str (Str_Buf, "[SC] sigq-cap-d1: FAIL" & ASCII.LF, S_Cap1_Fail_VA, S_Cap1_Fail_Len);
      Emit_Str (Str_Buf, "[SC] fork-child: PASS" & ASCII.LF, S_Chd_Pass_VA, S_Chd_Pass_Len);
      Emit_Str (Str_Buf, "[SC] fork-child: FAIL" & ASCII.LF, S_Chd_Fail_VA, S_Chd_Fail_Len);
      Emit_Str (Str_Buf, "[SC] fork-parent: PASS" & ASCII.LF, S_Par_Pass_VA, S_Par_Pass_Len);
      Emit_Str (Str_Buf, "[SC] fork-parent: FAIL" & ASCII.LF, S_Par_Fail_VA, S_Par_Fail_Len);
      Emit_Str (Str_Buf, "[SC] pipe-ipc: PASS" & ASCII.LF, S_IPC_Pass_VA, S_IPC_Pass_Len);
      Emit_Str (Str_Buf, "[SC] pipe-ipc: FAIL" & ASCII.LF, S_IPC_Fail_VA, S_IPC_Fail_Len);
      Emit_Str (Str_Buf, "[SC] sigstop/ret: PASS" & ASCII.LF, S_Stop_Pass_VA, S_Stop_Pass_Len);
      Emit_Str (Str_Buf, "[SC] sigstop/ret: FAIL" & ASCII.LF, S_Stop_Fail_VA, S_Stop_Fail_Len);
      Emit_Str (Str_Buf, "[SC] wait: PASS" & ASCII.LF, S_Wait_Pass_VA, S_Wait_Pass_Len);
      Emit_Str (Str_Buf, "[SC] wait: FAIL" & ASCII.LF, S_Wait_Fail_VA, S_Wait_Fail_Len);
      Emit_Str (Str_Buf, "[SC] fork: FAIL" & ASCII.LF, S_Fork_Fail_VA, S_Fork_Fail_Len);
      Emit_Str (Str_Buf, "[SC] sig-kill: FAIL" & ASCII.LF, S_SigK_Fail_VA, S_SigK_Fail_Len);
      Emit_Str (Str_Buf, "[SC] exec: FAIL" & ASCII.LF, S_Exec_Fail_VA, S_Exec_Fail_Len);
      Emit_Str (Str_Buf, "R/programs/base/exec_test", S_ExPath_VA, S_ExPath_Len);
      Emit_Str (Str_Buf, "/R/programs/base/exec_test", S_ExLead_VA, S_ExLead_Len);
      Emit_Str (Str_Buf, "R/programs/base/", S_ExDir_VA, S_ExDir_Len);
      Emit_Str (Str_Buf, "R/programs/base/nope", S_ExMiss_VA, S_ExMiss_Len);

      Emit_Str (Exec_Buf, "[SC] exec: PASS" & ASCII.LF, E_Pass_VA, E_Pass_Len);
      Emit_Str (Exec_Buf, "[SC] exec: FAIL arg" & ASCII.LF, E_Fail_VA, E_Fail_Len);

      Emit_Load_U64 (Exec_Buf, 1, Exec_Magic_Arg);
      Emit_CMP_Reg (Exec_Buf, 0, 1);
      E_Fail_Br := Emit_B_Cond (Exec_Buf, Cond_NE);
      Emit_Write_Const (Exec_Buf, PCB.FD_Num_Dev_Out, E_Pass_VA, E_Pass_Len);
      E_Exit_Br := Emit_B (Exec_Buf);
      Patch_Cond (Exec_Buf, E_Fail_Br, Exec_Buf.Code_Idx);
      Emit_Write_Const (Exec_Buf, PCB.FD_Num_Dev_Out, E_Fail_VA, E_Fail_Len);
      Patch_B (Exec_Buf, E_Exit_Br, Exec_Buf.Code_Idx);
      Emit_MOVZ (Exec_Buf, 0, 0, 0);
      Emit_Syscall (Exec_Buf, Sys_Exit);
      Emit_B_Here (Exec_Buf);
      Exec_Img_Len := Exec_Buf.Str_Off;

      --  Jump over inline signal handlers
      Skip_Handler_Br := Emit_B (Main_Buf);

      --  Handler 1 (Sig_Invi): stores (x0, x1) at [Default_Brk_Base + 0x10, +0x18], then sys_sigret
      Handler_VA := Test_Code_VA + Main_Buf.Code_Idx * 4;
      Emit_Load_U64 (Main_Buf, 2, PCB.Default_Brk_Base);
      Emit_STR_U64 (Main_Buf, 0, 2, 16);
      Emit_STR_U64 (Main_Buf, 1, 2, 24);
      Emit_Syscall (Main_Buf, Sys_Sigret);
      Emit_B_Here (Main_Buf);

      --  Handler 2 (Sig_Pwr): while Sig_Pwr is masked by delivery, fill queue with Sig_Pwr
      Cap_Handler_VA := Test_Code_VA + Main_Buf.Code_Idx * 4;
      Cap_Skip_Br := Emit_CBNZ (Main_Buf, 1);     -- nested deliveries (x1 = 1) just sigret
      Emit_Syscall (Main_Buf, Sys_Getpid);
      Emit_MOV_Reg (Main_Buf, 24, 0);             -- x24 = self PID
      Emit_MOVZ (Main_Buf, 25, 0, 0);             -- x25 = accepted count
      Cap_Loop_Idx := Main_Buf.Code_Idx;
      Emit_MOV_Reg (Main_Buf, 0, 24);
      Emit_MOVZ (Main_Buf, 1, Sig_Pwr, 0);
      Emit_MOVZ (Main_Buf, 2, 1, 0);              -- x1 = 1 marks filler entry
      Emit_Syscall (Main_Buf, Sys_Sigqueue);
      Cap_Done_Br := Emit_CBNZ (Main_Buf, 0);     -- stop when sys_sigqueue returns -1 (full)
      Emit_ADD_Imm (Main_Buf, 25, 25, 1);
      Patch_B (Main_Buf, Emit_B (Main_Buf), Cap_Loop_Idx);
      Patch_Cond (Main_Buf, Cap_Done_Br, Main_Buf.Code_Idx);
      Emit_Load_U64 (Main_Buf, 2, PCB.Default_Brk_Base);
      Emit_STR_U64 (Main_Buf, 25, 2, 32);         -- store measured capacity at [heap + 0x20]
      Patch_Cond (Main_Buf, Cap_Skip_Br, Main_Buf.Code_Idx);
      Emit_Syscall (Main_Buf, Sys_Sigret);
      Emit_B_Here (Main_Buf);

      --  Handler 3 (Sig_Memv): stores (x0, x1) at [Default_Brk_Base + 0x30, +0x38],
      --  advances saved ELR_EL1 in Sig_Frame_Record ([sp + 0x100]) by 4, then sys_sigret
      Memv_Handler_VA := Test_Code_VA + Main_Buf.Code_Idx * 4;
      Emit_Load_U64 (Main_Buf, 2, PCB.Default_Brk_Base);
      Emit_STR_U64 (Main_Buf, 0, 2, 48);
      Emit_STR_U64 (Main_Buf, 1, 2, 56);
      Emit_ADD_Imm (Main_Buf, 4, 31, 0);          -- x4 = SP_EL0 (Sig_Frame_Record)
      Emit_LDR_U64 (Main_Buf, 3, 4, 16#100#);     -- saved ELR_EL1
      Emit_ADD_Imm (Main_Buf, 3, 3, 4);           -- skip faulting 4-byte ldr
      Emit_STR_U64 (Main_Buf, 3, 4, 16#100#);
      Emit_Syscall (Main_Buf, Sys_Sigret);
      Emit_B_Here (Main_Buf);

      Patch_B (Main_Buf, Skip_Handler_Br, Main_Buf.Code_Idx);

      --  1. sys_write (0x12) with 6-channel FD layout (Order A)
      --     0=devin, 1=devout, 2=progin, 3=progout, 4=deverr, 5=progerr
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Out, S_Start_VA, S_Start_Len);
      Expect_Eq_U64 (Main_Buf, 0, S_Start_Len);
      Emit_Write_Const (Main_Buf, 99, S_Start_VA, 1);
      Expect_Neg1 (Main_Buf);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_In, S_Start_VA, 1);
      Expect_Neg1 (Main_Buf);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Prog_In, S_Start_VA, 1);
      Expect_Neg1 (Main_Buf);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Out, 0, 4);
      Expect_Neg1 (Main_Buf);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Out, VA_Limit, 1);
      Expect_Neg1 (Main_Buf);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Out, S_Start_VA, 0);
      Expect_Zero (Main_Buf);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Prog_Out, S_Pout_VA, S_Pout_Len);
      Expect_Eq_U64 (Main_Buf, 0, S_Pout_Len);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Err, S_Derr_VA, S_Derr_Len);
      Expect_Eq_U64 (Main_Buf, 0, S_Derr_Len);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Prog_Err, S_Perr_VA, S_Perr_Len);
      Expect_Eq_U64 (Main_Buf, 0, S_Perr_Len);
      Emit_Report (Main_Buf, S_Wr_Pass_VA, S_Wr_Pass_Len, S_Wr_Fail_VA, S_Wr_Fail_Len);

      --  2. sys_getpid (0x08) -> x19 = parent PID
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Getpid);
      Emit_MOV_Reg (Main_Buf, 19, 0);
      Expect_Ne_Zero (Main_Buf, 19);
      Emit_Report (Main_Buf, S_Pid_Pass_VA, S_Pid_Pass_Len, S_Pid_Fail_VA, S_Pid_Fail_Len);

      --  3. sys_setheap (0x30) -> x20 = heap base
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Setheap);
      Emit_MOV_Reg (Main_Buf, 20, 0);
      Expect_Eq_U64 (Main_Buf, 0, PCB.Default_Brk_Base);
      Emit_Load_U64 (Main_Buf, 0, PCB.Default_Brk_Base - Page_Size);
      Emit_Syscall (Main_Buf, Sys_Setheap);
      Expect_Eq_Reg (Main_Buf, 0, 20);
      Emit_Load_U64 (Main_Buf, 0, PCB.Default_Brk_Max + Page_Size);
      Emit_Syscall (Main_Buf, Sys_Setheap);
      Expect_Eq_Reg (Main_Buf, 0, 20);
      Emit_Load_U64 (Main_Buf, 0, PCB.Default_Brk_Base + Page_Size);
      Emit_Syscall (Main_Buf, Sys_Setheap);
      Expect_Eq_U64 (Main_Buf, 0, PCB.Default_Brk_Base + Page_Size);
      Emit_Load_U64 (Main_Buf, 1, Heap_Magic_Par);
      Emit_STR_U64 (Main_Buf, 1, 20);
      Emit_LDR_U64 (Main_Buf, 2, 20);
      Expect_Eq_U64 (Main_Buf, 2, Heap_Magic_Par);
      Emit_Load_U64 (Main_Buf, 0, PCB.Default_Brk_Base + 16#0800#);
      Emit_Syscall (Main_Buf, Sys_Setheap);
      Expect_Eq_U64 (Main_Buf, 0, PCB.Default_Brk_Base + 16#0800#);
      Emit_MOVZ (Main_Buf, 0, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Setheap);
      Expect_Eq_U64 (Main_Buf, 0, PCB.Default_Brk_Base + 16#0800#);
      Emit_Report (Main_Buf, S_Heap_Pass_VA, S_Heap_Pass_Len, S_Heap_Fail_VA, S_Heap_Fail_Len);

      --  4. sys_sig (0x0A) — invalid PID, out-of-range signal, and non-terminating SIGSUCC
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, 0, 0);
      Emit_MOVZ (Main_Buf, 1, Sig_Kill, 0);
      Emit_Syscall (Main_Buf, Sys_Sig);
      Expect_Neg1 (Main_Buf);
      Emit_MOV_Reg (Main_Buf, 0, 19);
      Emit_MOVZ (Main_Buf, 1, PCB.Max_Signals, 0);
      Emit_Syscall (Main_Buf, Sys_Sig);
      Expect_Neg1 (Main_Buf);
      Emit_MOV_Reg (Main_Buf, 0, 19);
      Emit_MOVZ (Main_Buf, 1, Sig_Succ, 0);
      Emit_Syscall (Main_Buf, Sys_Sig);
      Expect_Zero (Main_Buf);
      Emit_Report (Main_Buf, S_Sig_Pass_VA, S_Sig_Pass_Len, S_Sig_Fail_VA, S_Sig_Fail_Len);

      --  4b. sys_sigreg / sys_sigqueue / sys_sigret
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, Sig_Kill, 0); -- SIGKILL is uncatchable
      Emit_Load_U64 (Main_Buf, 1, Handler_VA);
      Emit_Syscall (Main_Buf, Sys_Sigreg);
      Expect_Neg1 (Main_Buf);
      Emit_MOVZ (Main_Buf, 0, Sig_Invi, 0);
      Emit_Load_U64 (Main_Buf, 1, Handler_VA + 2);
      Emit_Syscall (Main_Buf, Sys_Sigreg);
      Expect_Neg1 (Main_Buf);
      Emit_MOVZ (Main_Buf, 0, Sig_Invi, 0);
      Emit_Load_U64 (Main_Buf, 1, Handler_VA);
      Emit_Syscall (Main_Buf, Sys_Sigreg);
      Expect_Zero (Main_Buf);
      Emit_MOV_Reg (Main_Buf, 0, 19);
      Emit_MOVZ (Main_Buf, 1, Sig_Invi, 0);
      Emit_Load_U64 (Main_Buf, 2, Sig_Magic_Val);
      Emit_Syscall (Main_Buf, Sys_Sigqueue);
      Expect_Zero (Main_Buf);
      Emit_LDR_U64 (Main_Buf, 2, 20, 16);
      Expect_Eq_U64 (Main_Buf, 2, Unsigned_64 (Sig_Invi));
      Emit_LDR_U64 (Main_Buf, 2, 20, 24);
      Expect_Eq_U64 (Main_Buf, 2, Sig_Magic_Val);
      Emit_Report (Main_Buf, S_SigQ_Pass_VA, S_SigQ_Pass_Len, S_SigQ_Fail_VA, S_SigQ_Fail_Len);

      --  4c. Depth-0 queue capacity check (expect 16 - 0^2 = 16)
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, Sig_Pwr, 0);
      Emit_Load_U64 (Main_Buf, 1, Cap_Handler_VA);
      Emit_Syscall (Main_Buf, Sys_Sigreg);
      Expect_Zero (Main_Buf);
      Emit_STR_U64 (Main_Buf, 23, 20, 32);
      Emit_MOV_Reg (Main_Buf, 0, 19);
      Emit_MOVZ (Main_Buf, 1, Sig_Pwr, 0);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Sigqueue);
      Expect_Zero (Main_Buf);
      Emit_LDR_U64 (Main_Buf, 2, 20, 32);
      Expect_Eq_U64 (Main_Buf, 2, 16);
      Emit_Report (Main_Buf, S_Cap0_Pass_VA, S_Cap0_Pass_Len, S_Cap0_Fail_VA, S_Cap0_Fail_Len);

      --  4d. Caught SIGMEMV handler via NULL load data abort
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, Sig_Memv, 0);
      Emit_Load_U64 (Main_Buf, 1, Memv_Handler_VA);
      Emit_Syscall (Main_Buf, Sys_Sigreg);
      Expect_Zero (Main_Buf);
      Emit_MOVZ (Main_Buf, 2, 1, 0);
      Emit_STR_U64 (Main_Buf, 2, 20, 56);        -- sentinel 1 in FAR slot
      Emit_STR_U64 (Main_Buf, 23, 20, 48);       -- 0 in sig slot
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_LDR_U64 (Main_Buf, 2, 2, 0);          -- faulting load from NULL (FAR = 0)
      Emit_LDR_U64 (Main_Buf, 2, 20, 48);
      Expect_Eq_U64 (Main_Buf, 2, Unsigned_64 (Sig_Memv));
      Emit_LDR_U64 (Main_Buf, 2, 20, 56);
      Expect_Eq_U64 (Main_Buf, 2, 0);
      Emit_Report (Main_Buf, S_Memv_Pass_VA, S_Memv_Pass_Len, S_Memv_Fail_VA, S_Memv_Fail_Len);

      --  4e. sys_lpbpipe (0x34) + write/read/close/double-close
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Lpbpipe);
      Emit_MOV_Reg (Main_Buf, 26, 0);            -- x26 = lpb_fd (expect 6, first slot after 0..5)
      Expect_Eq_U64 (Main_Buf, 26, 6);
      Emit_Load_U64 (Main_Buf, 1, Pipe_Magic_A);
      Emit_STR_U64 (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_STR_U64 (Main_Buf, 23, 20, Off_Pipe_Rd);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_LDR_U64 (Main_Buf, 2, 20, Off_Pipe_Rd);
      Expect_Eq_U64 (Main_Buf, 2, Pipe_Magic_A);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Neg1 (Main_Buf);                    -- double-close
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Neg1 (Main_Buf);                    -- read after close
      Emit_Report (Main_Buf, S_Lpb_Pass_VA, S_Lpb_Pass_Len, S_Lpb_Fail_VA, S_Lpb_Fail_Len);

      --  4f. sys_spxpipe (0x32) — bad ptr, wrong-direction ops, round-trip, EOF
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Spxpipe);
      Expect_Neg1 (Main_Buf);
      Emit_ADD_Imm (Main_Buf, 0, 20, Off_FDs_Pair + 1);
      Emit_Syscall (Main_Buf, Sys_Spxpipe);
      Expect_Neg1 (Main_Buf);                    -- unaligned ptr
      Emit_ADD_Imm (Main_Buf, 0, 20, Off_FDs_Pair);
      Emit_Syscall (Main_Buf, Sys_Spxpipe);
      Expect_Zero (Main_Buf);
      Emit_LDR_U64 (Main_Buf, 26, 20, Off_FDs_Pair);     -- r_fd = 6
      Emit_LDR_U64 (Main_Buf, 27, 20, Off_FDs_Pair + 8); -- w_fd = 7
      Expect_Ne_Reg (Main_Buf, 26, 27);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Neg1 (Main_Buf);                    -- cannot write read end
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Neg1 (Main_Buf);                    -- cannot read write end
      Emit_Load_U64 (Main_Buf, 1, Pipe_Magic_B);
      Emit_STR_U64 (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_STR_U64 (Main_Buf, 23, 20, Off_Pipe_Rd);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_LDR_U64 (Main_Buf, 2, 20, Off_Pipe_Rd);
      Expect_Eq_U64 (Main_Buf, 2, Pipe_Magic_B);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Zero (Main_Buf);                    -- EOF with Writers = 0
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_Report (Main_Buf, S_Spx_Pass_VA, S_Spx_Pass_Len, S_Spx_Fail_VA, S_Spx_Fail_Len);

      --  4g. sys_dpxpipe (0x33) — bidirectional A->B and B->A, broken pipe + EOF on close
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Dpxpipe);
      Expect_Neg1 (Main_Buf);
      Emit_ADD_Imm (Main_Buf, 0, 20, Off_FDs_Pair);
      Emit_Syscall (Main_Buf, Sys_Dpxpipe);
      Expect_Zero (Main_Buf);
      Emit_LDR_U64 (Main_Buf, 26, 20, Off_FDs_Pair);     -- fd_a = 6
      Emit_LDR_U64 (Main_Buf, 27, 20, Off_FDs_Pair + 8); -- fd_b = 7
      --  A -> B
      Emit_Load_U64 (Main_Buf, 1, Pipe_Magic_A);
      Emit_STR_U64 (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_STR_U64 (Main_Buf, 23, 20, Off_Pipe_Rd);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_LDR_U64 (Main_Buf, 2, 20, Off_Pipe_Rd);
      Expect_Eq_U64 (Main_Buf, 2, Pipe_Magic_A);
      --  B -> A
      Emit_Load_U64 (Main_Buf, 1, Pipe_Magic_B);
      Emit_STR_U64 (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_STR_U64 (Main_Buf, 23, 20, Off_Pipe_Rd);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_LDR_U64 (Main_Buf, 2, 20, Off_Pipe_Rd);
      Expect_Eq_U64 (Main_Buf, 2, Pipe_Magic_B);
      --  Close B -> A sees broken pipe on write and EOF on read
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Neg1 (Main_Buf);                    -- broken pipe
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Zero (Main_Buf);                    -- EOF
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_Report (Main_Buf, S_Dpx_Pass_VA, S_Dpx_Pass_Len, S_Dpx_Fail_VA, S_Dpx_Fail_Len);

      --  4h. sys_dup (0x15) & sys_dedup (0x16) + writer refcount preservation
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOVZ (Main_Buf, 0, 99, 0);
      Emit_Syscall (Main_Buf, Sys_Dup);
      Expect_Neg1 (Main_Buf);
      Emit_MOVZ (Main_Buf, 0, 6, 0);
      Emit_Syscall (Main_Buf, Sys_Dup);
      Expect_Neg1 (Main_Buf);                    -- closed FD
      Emit_MOVZ (Main_Buf, 0, 99, 0);
      Emit_Syscall (Main_Buf, Sys_Dedup);
      Expect_Neg1 (Main_Buf);
      Emit_MOVZ (Main_Buf, 0, 6, 0);
      Emit_Syscall (Main_Buf, Sys_Dedup);
      Expect_Neg1 (Main_Buf);                    -- closed FD
      Emit_ADD_Imm (Main_Buf, 0, 20, Off_FDs_Pair);
      Emit_Syscall (Main_Buf, Sys_Spxpipe);
      Expect_Zero (Main_Buf);
      Emit_LDR_U64 (Main_Buf, 26, 20, Off_FDs_Pair);     -- r_fd = 6
      Emit_LDR_U64 (Main_Buf, 27, 20, Off_FDs_Pair + 8); -- w_fd = 7
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Dup);
      Emit_MOV_Reg (Main_Buf, 28, 0);            -- dup1 = 8
      Expect_Eq_U64 (Main_Buf, 28, 8);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Dup);          -- dup2 = 9
      Emit_STR_U64 (Main_Buf, 0, 20, Off_FDs_Pair);
      Expect_Eq_U64 (Main_Buf, 0, 9);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Dedup);        -- collapses dup1 + dup2 -> 2
      Expect_Eq_U64 (Main_Buf, 0, 2);
      Emit_MOV_Reg (Main_Buf, 0, 28);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Neg1 (Main_Buf);                    -- dup1 already closed
      Emit_LDR_U64 (Main_Buf, 0, 20, Off_FDs_Pair);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Neg1 (Main_Buf);                    -- dup2 already closed
      --  w_fd still works after dedup
      Emit_Load_U64 (Main_Buf, 1, Pipe_Magic_A);
      Emit_STR_U64 (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_STR_U64 (Main_Buf, 23, 20, Off_Pipe_Rd);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_LDR_U64 (Main_Buf, 2, 20, Off_Pipe_Rd);
      Expect_Eq_U64 (Main_Buf, 2, Pipe_Magic_A);
      --  dup refcount survives closing original w_fd
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Dup);
      Emit_MOV_Reg (Main_Buf, 28, 0);            -- dup1 = 8
      Expect_Eq_U64 (Main_Buf, 28, 8);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_Load_U64 (Main_Buf, 1, Pipe_Magic_B);
      Emit_STR_U64 (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_STR_U64 (Main_Buf, 23, 20, Off_Pipe_Rd);
      Emit_MOV_Reg (Main_Buf, 0, 28);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_LDR_U64 (Main_Buf, 2, 20, Off_Pipe_Rd);
      Expect_Eq_U64 (Main_Buf, 2, Pipe_Magic_B);
      Emit_MOV_Reg (Main_Buf, 0, 28);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Zero (Main_Buf);                    -- EOF after final dup closes
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_Report (Main_Buf, S_Dup_Pass_VA, S_Dup_Pass_Len, S_Dup_Fail_VA, S_Dup_Fail_Len);

      --  Pre-fork spxpipe for cross-process IPC test (x26 = ipc_r, x27 = ipc_w)
      Emit_MOVZ (Main_Buf, 26, 99, 0);
      Emit_MOVZ (Main_Buf, 27, 99, 0);
      Emit_ADD_Imm (Main_Buf, 0, 20, Off_IPC_Pair);
      Emit_Syscall (Main_Buf, Sys_Spxpipe);
      IPC_Fail_Br := Emit_CBNZ (Main_Buf, 0);
      Emit_LDR_U64 (Main_Buf, 26, 20, Off_IPC_Pair);
      Emit_LDR_U64 (Main_Buf, 27, 20, Off_IPC_Pair + 8);
      Patch_Cond (Main_Buf, IPC_Fail_Br, Main_Buf.Code_Idx);

      --  5. sys_fork (0x00)
      Emit_Syscall (Main_Buf, Sys_Fork);
      Emit_CMN_Imm (Main_Buf, 0, 1);
      Fork_Err_Br := Emit_B_Cond (Main_Buf, Cond_EQ);
      Fork_Chd_Br := Emit_CBZ (Main_Buf, 0);

      --  Parent path
      Emit_MOV_Reg (Main_Buf, 21, 0);
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Expect_Ne_Reg (Main_Buf, 21, 19);
      Emit_Load_U64 (Main_Buf, 22, 2_000_000);
      Loop_Idx := Main_Buf.Code_Idx;
      Emit_SUBS_Imm (Main_Buf, 22, 22, 1);
      Loop_Br := Emit_B_Cond (Main_Buf, Cond_NE);
      Patch_Cond (Main_Buf, Loop_Br, Loop_Idx);
      Emit_LDR_U64 (Main_Buf, 2, 20);
      Expect_Eq_U64 (Main_Buf, 2, Heap_Magic_Par);
      Emit_Report (Main_Buf, S_Par_Pass_VA, S_Par_Pass_Len, S_Par_Fail_VA, S_Par_Fail_Len);

      --  5.1 Cross-process pipe IPC: close parent's write end, read child's msg, verify EOF
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_STR_U64 (Main_Buf, 23, 20, Off_Pipe_Rd);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Eq_U64 (Main_Buf, 0, 8);
      Emit_LDR_U64 (Main_Buf, 2, 20, Off_Pipe_Rd);
      Expect_Eq_U64 (Main_Buf, 2, Pipe_Magic_C);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Rd);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Read);
      Expect_Zero (Main_Buf);                    -- EOF after child closed ipc_w
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      Emit_Report (Main_Buf, S_IPC_Pass_VA, S_IPC_Pass_Len, S_IPC_Fail_VA, S_IPC_Fail_Len);

      --  5a/5b. SIGSTOP / SIGRET + sys_wait (0x0F):
      --  Poll with Wait_NoHang (yields on CPU 0), sending SIGRET until child exits and is reaped.
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_ADD_Imm (Main_Buf, 1, 20, 40);         -- status_ptr = heap + 0x28
      Emit_STR_U64 (Main_Buf, 23, 1);             -- clear status slot
      declare
         Wait_Loop_Idx  : constant Unsigned_64 := Main_Buf.Code_Idx;
         Reaped_Br      : Unsigned_64;
         Delay_Loop_Idx : Unsigned_64;
         Delay_Br       : Unsigned_64;
      begin
         Emit_MOV_Reg (Main_Buf, 0, 21);          -- target_pid = child PID
         Emit_ADD_Imm (Main_Buf, 1, 20, 40);      -- status_ptr = heap + 0x28
         Emit_MOVZ (Main_Buf, 2, 1, 0);           -- Wait_NoHang
         Emit_Syscall (Main_Buf, Sys_Wait);
         Emit_CMP_Reg (Main_Buf, 0, 21);
         Reaped_Br := Emit_B_Cond (Main_Buf, Cond_EQ);
         Emit_MOV_Reg (Main_Buf, 0, 21);
         Emit_MOVZ (Main_Buf, 1, Sig_Ret, 0);     -- wake child if stopped
         Emit_Syscall (Main_Buf, Sys_Sig);
         Emit_Load_U64 (Main_Buf, 22, 500_000);   -- pause between polls
         Delay_Loop_Idx := Main_Buf.Code_Idx;
         Emit_SUBS_Imm (Main_Buf, 22, 22, 1);
         Delay_Br := Emit_B_Cond (Main_Buf, Cond_NE);
         Patch_Cond (Main_Buf, Delay_Br, Delay_Loop_Idx);
         Patch_B (Main_Buf, Emit_B (Main_Buf), Wait_Loop_Idx);
         Patch_Cond (Main_Buf, Reaped_Br, Main_Buf.Code_Idx);
      end;
      Emit_Report (Main_Buf, S_Stop_Pass_VA, S_Stop_Pass_Len, S_Stop_Fail_VA, S_Stop_Fail_Len);

      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_LDR_U64 (Main_Buf, 2, 20, 40);
      Expect_Eq_U64 (Main_Buf, 2, Unsigned_64'Last); -- -1 from SIGKILL
      Emit_MOVZ (Main_Buf, 0, 0, 0);                 -- any child
      Emit_MOVZ (Main_Buf, 1, 0, 0);                 -- ignore status
      Emit_MOVZ (Main_Buf, 2, 1, 0);                 -- Wait_NoHang
      Emit_Syscall (Main_Buf, Sys_Wait);
      Expect_Neg1 (Main_Buf);                        -- no children left
      Emit_Report (Main_Buf, S_Wait_Pass_VA, S_Wait_Pass_Len, S_Wait_Fail_VA, S_Wait_Fail_Len);

      After_Fork_Br := Emit_B (Main_Buf);

      --  Fork error path
      Patch_Cond (Main_Buf, Fork_Err_Br, Main_Buf.Code_Idx);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Out, S_Fork_Fail_VA, S_Fork_Fail_Len);
      Emit_B_Here (Main_Buf);

      --  Child path (Depth = 1)
      Patch_Cond (Main_Buf, Fork_Chd_Br, Main_Buf.Code_Idx);
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Getpid);
      Emit_MOV_Reg (Main_Buf, 21, 0);
      Expect_Ne_Zero (Main_Buf, 21);
      Expect_Ne_Reg (Main_Buf, 21, 19);
      Emit_LDR_U64 (Main_Buf, 2, 20);
      Expect_Eq_U64 (Main_Buf, 2, Heap_Magic_Par);
      Emit_Load_U64 (Main_Buf, 1, Heap_Magic_Chd);
      Emit_STR_U64 (Main_Buf, 1, 20);
      Emit_LDR_U64 (Main_Buf, 2, 20);
      Expect_Eq_U64 (Main_Buf, 2, Heap_Magic_Chd);
      Emit_Report (Main_Buf, S_Chd_Pass_VA, S_Chd_Pass_Len, S_Chd_Fail_VA, S_Chd_Fail_Len);

      --  Depth-1 queue capacity check (expect 16 - 1^2 = 15)
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      Emit_STR_U64 (Main_Buf, 23, 20, 32);
      Emit_MOV_Reg (Main_Buf, 0, 21);
      Emit_MOVZ (Main_Buf, 1, Sig_Pwr, 0);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Sigqueue);
      Expect_Zero (Main_Buf);
      Emit_LDR_U64 (Main_Buf, 2, 20, 32);
      Expect_Eq_U64 (Main_Buf, 2, 15);
      Emit_Report (Main_Buf, S_Cap1_Pass_VA, S_Cap1_Pass_Len, S_Cap1_Fail_VA, S_Cap1_Fail_Len);

      --  Close read end, send Pipe_Magic_C to parent, close write end to deliver EOF
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Emit_Load_U64 (Main_Buf, 1, Pipe_Magic_C);
      Emit_STR_U64 (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_ADD_Imm (Main_Buf, 1, 20, Off_Pipe_Wr);
      Emit_MOVZ (Main_Buf, 2, 8, 0);
      Emit_Syscall (Main_Buf, Sys_Write);
      Emit_MOV_Reg (Main_Buf, 0, 27);
      Emit_Syscall (Main_Buf, Sys_Close);

      --  Self-stop with SIGSTOP (1); parent wakes us with SIGRET (2)
      Emit_MOV_Reg (Main_Buf, 0, 21);
      Emit_MOVZ (Main_Buf, 1, Sig_Stop, 0);
      Emit_Syscall (Main_Buf, Sys_Sig);

      --  Self-deliver SIGKILL (0)
      Emit_MOV_Reg (Main_Buf, 0, 21);
      Emit_MOVZ (Main_Buf, 1, Sig_Kill, 0);
      Emit_Syscall (Main_Buf, Sys_Sig);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Out, S_SigK_Fail_VA, S_SigK_Fail_Len);
      Emit_MOVZ (Main_Buf, 0, 99, 0);
      Emit_Syscall (Main_Buf, Sys_Exit);
      Emit_B_Here (Main_Buf);

      --  6. sys_exec (0x01) loading from VFS path (R/programs/base/exec_test)
      Patch_B (Main_Buf, After_Fork_Br, Main_Buf.Code_Idx);
      Emit_MOVZ (Main_Buf, 23, 0, 0);
      --  Reject NULL path
      Emit_MOVZ (Main_Buf, 0, 0, 0);
      Emit_MOVZ (Main_Buf, 1, 4, 0);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_MOVZ (Main_Buf, 3, 0, 0);
      Emit_MOVZ (Main_Buf, 4, 0, 0);
      Emit_MOVZ (Main_Buf, 5, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Expect_Neg1 (Main_Buf);
      --  Reject leading '/'
      Emit_Load_U64 (Main_Buf, 0, S_ExLead_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExLead_Len);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_MOVZ (Main_Buf, 3, 0, 0);
      Emit_MOVZ (Main_Buf, 4, 0, 0);
      Emit_MOVZ (Main_Buf, 5, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Expect_Neg1 (Main_Buf);
      --  Reject directory (trailing '/')
      Emit_Load_U64 (Main_Buf, 0, S_ExDir_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExDir_Len);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_MOVZ (Main_Buf, 3, 0, 0);
      Emit_MOVZ (Main_Buf, 4, 0, 0);
      Emit_MOVZ (Main_Buf, 5, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Expect_Neg1 (Main_Buf);
      --  Reject nonexistent file
      Emit_Load_U64 (Main_Buf, 0, S_ExMiss_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExMiss_Len);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_MOVZ (Main_Buf, 3, 0, 0);
      Emit_MOVZ (Main_Buf, 4, 0, 0);
      Emit_MOVZ (Main_Buf, 5, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Expect_Neg1 (Main_Buf);
      --  Create R/programs/base/exec_test from EL0 and write image bytes
      Emit_Load_U64 (Main_Buf, 0, S_ExPath_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExPath_Len);
      Emit_MOVZ (Main_Buf, 2, VFS.Open_Create or VFS.Open_Write, 0);
      Emit_Syscall (Main_Buf, Sys_Open);
      Emit_MOV_Reg (Main_Buf, 26, 0);
      Expect_Eq_U64 (Main_Buf, 26, 6);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Load_U64 (Main_Buf, 1, Exec_Img_VA);
      Emit_Load_U64 (Main_Buf, 2, Exec_Img_Len);
      Emit_Syscall (Main_Buf, Sys_Write);
      Expect_Eq_U64 (Main_Buf, 0, Exec_Img_Len);
      Emit_MOV_Reg (Main_Buf, 0, 26);
      Emit_Syscall (Main_Buf, Sys_Close);
      Expect_Zero (Main_Buf);
      --  Reject file without owner Perm_X (Default_File_Mode)
      Emit_Load_U64 (Main_Buf, 0, S_ExPath_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExPath_Len);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_MOVZ (Main_Buf, 3, 0, 0);
      Emit_MOVZ (Main_Buf, 4, 0, 0);
      Emit_MOVZ (Main_Buf, 5, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Expect_Neg1 (Main_Buf);
      --  Grant Perm_X via sys_chattrs
      Emit_Load_U64 (Main_Buf, 0, S_ExPath_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExPath_Len);
      Emit_Load_U64 (Main_Buf, 2, Unsigned_64 (VFS.Default_Exec_Mode));
      Emit_Syscall (Main_Buf, Sys_Chattrs);
      Expect_Zero (Main_Buf);
      --  Reject unaligned entry_off and out-of-range entry_off
      Emit_Load_U64 (Main_Buf, 0, S_ExPath_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExPath_Len);
      Emit_MOVZ (Main_Buf, 2, 1, 0);
      Emit_MOVZ (Main_Buf, 3, 0, 0);
      Emit_MOVZ (Main_Buf, 4, 0, 0);
      Emit_MOVZ (Main_Buf, 5, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Expect_Neg1 (Main_Buf);
      Emit_Load_U64 (Main_Buf, 0, S_ExPath_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExPath_Len);
      Emit_Load_U64 (Main_Buf, 2, Exec_Img_Len);
      Emit_MOVZ (Main_Buf, 3, 0, 0);
      Emit_MOVZ (Main_Buf, 4, 0, 0);
      Emit_MOVZ (Main_Buf, 5, 0, 0);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Expect_Neg1 (Main_Buf);
      --  Abort before launching if any setup or rejection check failed
      Exec_Pre_Fail_Br := Emit_CBNZ (Main_Buf, 23);
      --  Valid exec from VFS path
      Emit_Load_U64 (Main_Buf, 0, S_ExPath_VA);
      Emit_Load_U64 (Main_Buf, 1, S_ExPath_Len);
      Emit_MOVZ (Main_Buf, 2, 0, 0);
      Emit_Load_U64 (Main_Buf, 3, Exec_Magic_Arg);
      Emit_Syscall (Main_Buf, Sys_Exec);
      Patch_Cond (Main_Buf, Exec_Pre_Fail_Br, Main_Buf.Code_Idx);
      Emit_Write_Const (Main_Buf, PCB.FD_Num_Dev_Out, S_Exec_Fail_VA, S_Exec_Fail_Len);
      Emit_MOVZ (Main_Buf, 0, 1, 0);
      Emit_Syscall (Main_Buf, Sys_Exit);
      Emit_B_Here (Main_Buf);

      if Main_Buf.Overflow then
         UART.Put_String ("SC: main overflow" & ASCII.LF);
      end if;
      if Str_Buf.Overflow then
         UART.Put_String ("SC: str overflow" & ASCII.LF);
      end if;
      if Exec_Buf.Overflow then
         UART.Put_String ("SC: exec overflow" & ASCII.LF);
      end if;

      Ok := not Main_Buf.Overflow
            and then not Str_Buf.Overflow
            and then not Exec_Buf.Overflow;

   end Build_Smoke_Image;

   procedure Test_Task_Trampoline (L1_PA : Unsigned_64)
     with Convention => C;

   procedure Test_Task_Trampoline (L1_PA : Unsigned_64) is
      Cur_Task    : constant SWKT_Types.Task_Handle := SWKT.Current_Task;
      P_Addr      : constant System.Address         := PCB.Alloc_PCB;
      Unused_DAIF : Unsigned_64;
      pragma Unreferenced (Unused_DAIF);
   begin
      if P_Addr = System.Null_Address then
         UART.Put_String ("SC: Alloc_PCB failed" & ASCII.LF);
         return;
      end if;

      Unused_DAIF := SWKT_Atomics.Save_And_Mask_IRQ;

      declare
         P : PCB.Process_Control_Block
           with Import, Address => P_Addr;
      begin
         P.TTBR0_PA    := L1_PA;
         P.UStack_Base := Test_Stack_Base;
         P.UStack_Top  := Test_Stack_Top;
         P.User_Entry  := Test_Code_VA;
         P.Brk_Base    := PCB.Default_Brk_Base;
         P.Brk_Mapped  := PCB.Default_Brk_Base;
         P.User_Brk    := PCB.Default_Brk_Base;
         P.State       := PCB.Proc_Running;
         P.Task_Handle := Unsigned_64 (To_Integer (Cur_Task));
      end;
      PCB.Set_Current (Natural (SWKT.Current_CPU), P_Addr);

      Asm (Template =>
             "dsb ishst" & ASCII.LF &
             "msr ttbr0_el1, %0" & ASCII.LF &
             "isb" & ASCII.LF &
             "tlbi vmalle1" & ASCII.LF &
             "dsb ish" & ASCII.LF &
             "isb",
           Inputs   => Unsigned_64'Asm_Input ("r", L1_PA),
           Clobber  => "memory",
           Volatile => True);

      Enter_EL0 (Test_Code_VA, Test_Stack_Top, 0);
   end Test_Task_Trampoline;

   procedure Run is
      L1_PA      : Unsigned_64;
      Code0_Raw  : System.Address;
      Code1_Raw  : System.Address;
      Aux_Raw    : System.Address;
      Stack_Raw  : System.Address;
      Code0_Addr : Unsigned_64;
      Code1_Addr : Unsigned_64;
      Aux_Addr   : Unsigned_64;
      Stack_Addr : Unsigned_64;
      Ok         : Boolean := False;
      T          : SWKT_Types.Task_Handle;
   begin
      L1_PA := MMU.Create_User_L1;
      if L1_PA = 0 then
         UART.Put_String ("SC: Create_User_L1 failed" & ASCII.LF);
         return;
      end if;

      Code0_Raw := Heap.Alloc (Heap.High_Heap, Page_Size);
      Code1_Raw := Heap.Alloc (Heap.High_Heap, Page_Size);
      Aux_Raw   := Heap.Alloc (Heap.High_Heap, Page_Size);
      Stack_Raw := Heap.Alloc (Heap.High_Heap, Page_Size);
      if Code0_Raw = System.Null_Address
        or else Code1_Raw = System.Null_Address
        or else Aux_Raw = System.Null_Address
        or else Stack_Raw = System.Null_Address
      then
         if Code0_Raw /= System.Null_Address then Heap.Free (Code0_Raw); end if;
         if Code1_Raw /= System.Null_Address then Heap.Free (Code1_Raw); end if;
         if Aux_Raw /= System.Null_Address then Heap.Free (Aux_Raw); end if;
         if Stack_Raw /= System.Null_Address then Heap.Free (Stack_Raw); end if;
         MMU.Free_User_Space (L1_PA, False);
         UART.Put_String ("SC: page alloc failed" & ASCII.LF);
         return;
      end if;

      Code0_Addr := Unsigned_64 (To_Integer (Code0_Raw));
      Code1_Addr := Unsigned_64 (To_Integer (Code1_Raw));
      Aux_Addr   := Unsigned_64 (To_Integer (Aux_Raw));
      Stack_Addr := Unsigned_64 (To_Integer (Stack_Raw));
      Zero_Page (Code0_Addr);
      Zero_Page (Code1_Addr);
      Zero_Page (Aux_Addr);
      Zero_Page (Stack_Addr);

      Build_Smoke_Image (Code0_Addr, Code1_Addr, Aux_Addr, Ok);
      if not Ok then
         Heap.Free (Code0_Raw);
         Heap.Free (Code1_Raw);
         Heap.Free (Aux_Raw);
         Heap.Free (Stack_Raw);
         MMU.Free_User_Space (L1_PA, False);
         UART.Put_String ("SC: image buffer overflow" & ASCII.LF);
         return;
      end if;

      MMU.Sync_Code_Page_4K (Code0_Addr);
      MMU.Sync_Code_Page_4K (Code1_Addr);
      MMU.Sync_Code_Page_4K (Aux_Addr);
      MMU.Broadcast_Icache_Flush;

      if not MMU.Map_User_Code_VA_4K (L1_PA, Test_Code_VA, Code0_Addr - Kernel_VA_Base) then
         Heap.Free (Code0_Raw);
         Heap.Free (Code1_Raw);
         Heap.Free (Aux_Raw);
         Heap.Free (Stack_Raw);
         MMU.Free_User_Space (L1_PA, False);
         UART.Put_String ("SC: Map_User_Code_VA_4K failed" & ASCII.LF);
         return;
      end if;

      if not MMU.Map_User_Code_VA_4K (L1_PA, Test_Code1_VA, Code1_Addr - Kernel_VA_Base) then
         Heap.Free (Code1_Raw);
         Heap.Free (Aux_Raw);
         Heap.Free (Stack_Raw);
         MMU.Free_User_Space (L1_PA, True);
         UART.Put_String ("SC: Map_User_Code_VA_4K code1 failed" & ASCII.LF);
         return;
      end if;

      if not MMU.Map_User_Code_VA_4K (L1_PA, Test_Aux_VA, Aux_Addr - Kernel_VA_Base) then
         Heap.Free (Aux_Raw);
         Heap.Free (Stack_Raw);
         MMU.Free_User_Space (L1_PA, True);
         UART.Put_String ("SC: Map_User_Code_VA_4K aux failed" & ASCII.LF);
         return;
      end if;

      if not MMU.Map_User_Data_VA_4K (L1_PA, Test_Stack_Base, Stack_Addr - Kernel_VA_Base) then
         Heap.Free (Stack_Raw);
         MMU.Free_User_Space (L1_PA, True);
         UART.Put_String ("SC: Map_User_Data_VA_4K failed" & ASCII.LF);
         return;
      end if;

      T := SWKT.Spawn
        (Entry_Addr => Test_Task_Trampoline'Address,
         Arg        => L1_PA,
         Tier       => SWKT_Types.Tier_Heavy,
         User_TTBR0 => L1_PA);

      if T = SWKT_Types.Null_Task then
         MMU.Free_User_Space (L1_PA, True);
         UART.Put_String ("SC: spawn failed" & ASCII.LF);
      end if;
   end Run;

end Syscall_Test;
