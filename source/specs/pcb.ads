with Interfaces;
with System;

package PCB is
   use Interfaces;

   Max_FDs            : constant := 16;
   Max_Signals        : constant := 32;
   Max_Procs          : constant := 64;
   Sig_Queue_Root_Cap : constant := 16; -- Max queue depth at generation 0
   Invalid_PID        : constant Unsigned_64 := 0;
   Init_PID           : constant Unsigned_64 := 1;
   Default_Brk_Base   : constant Unsigned_64 := 16#0000_0000_8000_0000#; -- 2 GiB
   Default_Brk_Max    : constant Unsigned_64 := 16#0000_0000_8100_0000#; -- 16 MiB cap

   Exec_Code_Base     : constant Unsigned_64 := 16#0000_0000_0040_0000#; -- 4 MiB
   Exec_Stack_Size    : constant Unsigned_64 := 16#0000_0000_0001_0000#; -- 64 KiB
   Exec_Stack_Top     : constant Unsigned_64 := 16#0000_0000_7FFF_0000#;
   Exec_Stack_Base    : constant Unsigned_64 := Exec_Stack_Top - Exec_Stack_Size;

   Wait_NoHang        : constant Unsigned_64 := 1;

   --  Standard 6-channel FD indices (Order A)
   FD_Num_Dev_In      : constant := 0;
   FD_Num_Dev_Out     : constant := 1;
   FD_Num_Prog_In     : constant := 2;
   FD_Num_Prog_Out    : constant := 3;
   FD_Num_Dev_Err     : constant := 4;
   FD_Num_Prog_Err    : constant := 5;

   FD_Flag_Read       : constant Unsigned_32 := 16#1#;
   FD_Flag_Write      : constant Unsigned_32 := 16#2#;
   FD_Flag_RW         : constant Unsigned_32 := FD_Flag_Read or FD_Flag_Write;

   type Process_State is
     (Proc_Unused,
      Proc_Runnable,
      Proc_Running,
      Proc_Blocked,
      Proc_Zombie);
   for Process_State use
     (Proc_Unused   => 0,
      Proc_Runnable => 1,
      Proc_Running  => 2,
      Proc_Blocked  => 3,
      Proc_Zombie   => 4);
   for Process_State'Size use 64;

   type FD_Kind is
     (FD_None,
      FD_Dev_In,
      FD_Dev_Out,
      FD_Prog_In,
      FD_Prog_Out,
      FD_Dev_Err,
      FD_Prog_Err,
      FD_VFS,
      FD_Pipe_R,
      FD_Pipe_W,
      FD_Pipe_Dpx,
      FD_Pipe_Lpb);
   for FD_Kind'Size use 32;

   type FD_Entry is record
      Kind    : FD_Kind     := FD_None;      -- +0
      Flags   : Unsigned_32 := 0;            -- +4
      Offset  : Unsigned_64 := 0;            -- +8
      Node_Id : Unsigned_64 := 0;            -- +16 (VFS inode or packed pipe ID(s))
   end record
     with Convention => C,
          Size       => 24 * 8;

   type FD_Table_Array is array (0 .. Max_FDs - 1) of FD_Entry
     with Convention => C;

   --  Signal handler slot (0 = SIG_DFL, 1 = SIG_IGN, else EL0 VA)
   type Sig_Handler_Array is array (0 .. Max_Signals - 1) of Unsigned_64
     with Convention => C;

   type GPR_Array is array (0 .. 30) of Unsigned_64
     with Convention => C;

   --  288-byte EL0 trap frame (must match vectors.S save/restore layout)
   type Trap_Frame_Record is record
      X        : GPR_Array;        -- +0x000 .. +0x0F7 (x0..x30)
      SP_EL0   : Unsigned_64 := 0; -- +0x0F8
      ELR_EL1  : Unsigned_64 := 0; -- +0x100
      SPSR_EL1 : Unsigned_64 := 0; -- +0x108
      Pad_0    : Unsigned_64 := 0; -- +0x110
      Pad_1    : Unsigned_64 := 0; -- +0x118
   end record
     with Convention => C,
          Alignment  => 16,
          Size       => 16#120# * 8;

   Trap_Frame_Size : constant Unsigned_64 := 16#120#;

   type Sig_Queue_Entry is record
      Sig   : Unsigned_32 := 0;
      Pad   : Unsigned_32 := 0;
      Value : Unsigned_64 := 0;
   end record
     with Convention => C,
          Size       => 16 * 8;

   type Sig_Queue_Array is array (0 .. Sig_Queue_Root_Cap - 1) of Sig_Queue_Entry
     with Convention => C;

   --  Saved on user stack (SP_EL0) before invoking a custom signal handler
   type Sig_Frame_Record is record
      Saved_TF   : Trap_Frame_Record;
      Saved_Mask : Unsigned_64 := 0;
      Pad_0      : Unsigned_64 := 0;
   end record
     with Convention => C,
          Alignment  => 16,
          Size       => 16#130# * 8;

   Sig_Frame_Size : constant Unsigned_64 := 16#130#;

   type Process_Control_Block is record
      --  0x000: Identity & lifecycle (fast assembly offsets)
      PID          : Unsigned_64   := Invalid_PID;   -- +0x000
      PPID         : Unsigned_64   := Invalid_PID;   -- +0x008
      State        : Process_State := Proc_Unused;   -- +0x010
      Exit_Code    : Integer_64    := 0;             -- +0x018

      --  0x020: Address space & stacks
      TTBR0_PA     : Unsigned_64   := 0;             -- +0x020 (PA of process L1 table)
      KStack_Top   : Unsigned_64   := 0;             -- +0x028 (higher-half VA)
      UStack_Base  : Unsigned_64   := 0;             -- +0x030 (EL0 VA)
      UStack_Top   : Unsigned_64   := 0;             -- +0x038 (EL0 VA)
      User_Brk     : Unsigned_64   := 0;             -- +0x040 (current heap end)
      User_Entry   : Unsigned_64   := 0;             -- +0x048 (initial EL0 PC)

      --  0x050: Saved EL0 trap frame pointer / return context
      Trap_Frame   : System.Address := System.Null_Address; -- +0x050
      Task_Handle  : Unsigned_64    := 0;                   -- +0x058 (SWKT task link)

      --  0x060: Signals
      Sig_Pending  : Unsigned_64       := 0;                -- +0x060 (bitmask)
      Sig_Mask     : Unsigned_64       := 0;                -- +0x068 (blocked bitmask)
      Sig_Handlers : Sig_Handler_Array := (others => 0);    -- +0x070 (256 bytes)

      --  0x170: File descriptor table (16 * 24 = 384 bytes)
      FDs          : FD_Table_Array;                        -- +0x170 .. +0x2EF

      --  0x2F0: Heap bounds (EL0 VA, used by sys_setheap)
      Brk_Base     : Unsigned_64    := 0;                   -- +0x2F0
      Brk_Mapped   : Unsigned_64    := 0;                   -- +0x2F8

      --  0x300: Descendance depth & unified signal queue
      Depth        : Unsigned_32         := 0;                  -- +0x300 (0 = root)
      Sig_Q_Head   : Unsigned_32         := 0;                  -- +0x304
      Sig_Q_Tail   : Unsigned_32         := 0;                  -- +0x308
      Sig_Q_Count  : Unsigned_32         := 0;                  -- +0x30C
      Sig_Q_Cap    : Unsigned_32         := Sig_Queue_Root_Cap; -- +0x310
      Sig_Q_Lock   : aliased Unsigned_32 := 0;                  -- +0x314
      Sig_Queue    : Sig_Queue_Array;                           -- +0x318 .. +0x417
      WDir_Id      : Unsigned_64         := 0;                  -- +0x418 (current working dir)
   end record
     with Convention => C,
          Alignment  => 64;

   --  Total size: 0x440 (1088 bytes, padded to 64-byte alignment)

   procedure Sys_Exit_Impl
     (Proc_Addr : System.Address;
      Exit_Code : Integer_64)
     with Export,
          Convention    => C,
          External_Name => "sys_exit_impl";

   function Sys_Wait_Impl
     (Proc_Addr  : System.Address;
      Target_PID : Unsigned_64;
      Status_Ptr : Unsigned_64;
      Options    : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_wait_impl";

   function Sys_Read_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64;
      Buf_VA    : Unsigned_64;
      Len       : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_read_impl";

   function Sys_Write_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64;
      Buf_VA    : Unsigned_64;
      Len       : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_write_impl";

   function Sys_Close_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_close_impl";

   function Sys_Dup_Impl
     (Proc_Addr : System.Address;
      Old_FD    : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_dup_impl";

   function Sys_Dedup_Impl
     (Proc_Addr : System.Address;
      Keep_FD   : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_dedup_impl";

   function Sys_Spxpipe_Impl
     (Proc_Addr : System.Address;
      FDs_Ptr   : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_spxpipe_impl";

   function Sys_Dpxpipe_Impl
     (Proc_Addr : System.Address;
      FDs_Ptr   : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_dpxpipe_impl";

   function Sys_Lpbpipe_Impl
     (Proc_Addr : System.Address) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_lpbpipe_impl";
          
   function Sys_Open_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Flags     : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_open_impl";

   function Sys_Lseek_Impl
     (Proc_Addr : System.Address;
      FD_Num    : Unsigned_64;
      Offset    : Integer_64;
      Whence    : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_lseek_impl";

   function Sys_Mkdir_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_mkdir_impl";

   function Sys_Mkfil_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_mkfil_impl";

   function Sys_Setwdir_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_setwdir_impl";

   function Sys_Chattrs_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Mode      : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_chattrs_impl";

   function Sys_Getattrs_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Out_VA    : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_getattrs_impl";

   function Sys_Unlink_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_unlink_impl";
          
   function Sys_Dirlist_Impl
     (Proc_Addr   : System.Address;
      Path_VA     : Unsigned_64;
      Path_Len    : Unsigned_64;
      Buf_VA      : Unsigned_64;
      Max_Entries : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_dirlist_impl";

   function Sys_Getwdir_Impl
     (Proc_Addr : System.Address;
      Buf_VA    : Unsigned_64;
      Buf_Len   : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_getwdir_impl";

   function Sys_Regfs_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      FS_Kind   : Unsigned_64;
      Mode      : Unsigned_64;
      Flags     : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_regfs_impl";

   function Sys_Sigreg_Impl
     (Proc_Addr : System.Address;
      Sig_Num   : Unsigned_64;
      Handler   : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_sigreg_impl";

   function Sys_Sigret_Impl
     (Proc_Addr : System.Address) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_sigret_impl";

   function Sys_Sigqueue_Impl
     (Target_PID : Unsigned_64;
      Sig_Num    : Unsigned_64;
      Value      : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_sigqueue_impl";

   function Sys_Setheap_Impl
     (Proc_Addr : System.Address;
      New_End   : Unsigned_64) return Unsigned_64
     with Export,
          Convention    => C,
          External_Name => "sys_setheap_impl";

   function Sys_Fork_Impl (Proc_Addr : System.Address) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_fork_impl";

   function Sys_Exec_Impl
     (Proc_Addr : System.Address;
      Path_VA   : Unsigned_64;
      Path_Len  : Unsigned_64;
      Entry_Off : Unsigned_64;
      Arg       : Unsigned_64;
      Args_VA   : Unsigned_64;
      Args_Len  : Unsigned_64) return Unsigned_64
     with Export,
          Convention    => C,
          External_Name => "sys_exec_impl";

   function Sys_Sig_Impl
     (Target_PID : Unsigned_64;
      Sig_Num    : Unsigned_64) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_sig_impl";
          
   function Sys_Shutdown_Impl
     (Proc_Addr : System.Address) return Integer_64
     with Export,
          Convention    => C,
          External_Name => "sys_shutdown_impl";

   procedure Fork_Child_Trampoline (Child_Addr : System.Address)
     with Export,
          Convention    => C,
          External_Name => "fork_child_trampoline";

   procedure Check_Pending_Signals (Proc_Addr : System.Address)
     with Export,
          Convention    => C,
          External_Name => "check_pending_signals";

   procedure On_Task_Switch
     (CPU_Idx : Unsigned_32;
      Task_H  : System.Address)
     with Export,
          Convention    => C,
          External_Name => "pcb_on_task_switch";

   function Alloc_PCB (Parent_PID : Unsigned_64 := Invalid_PID)
     return System.Address;

   function Find_By_PID (PID : Unsigned_64) return System.Address;

   procedure Set_Current (CPU_Idx : Natural; Proc : System.Address);
   function Get_Current (CPU_Idx : Natural) return System.Address;
end PCB;
