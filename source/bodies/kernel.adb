with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;
with CPU_Topology;
with DTB;
with GIC;
with Heap;
with Heap_Arenas;
with Slab;
with MMU;
with SWKT;
with SWKT_Test;
with SWKT_Types;
with Timer;
with UART;
with SMP;
with Log_Ring;
with EL0_Entry;
-- with Syscall_Test;
with VFS;
with VFS_Test;
with Shell_Boot;
with Kernel_Version;

package body Kernel is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;

   Kernel_End : Character
     with Import,
          Convention    => C,
          External_Name => "__kernel_end";

   Stack_Bottom_Sym : Character
     with Import,
          Convention    => C,
          External_Name => "__stack_bottom";

   Stack_Top_Sym : Character
     with Import,
          Convention    => C,
          External_Name => "__stack_top";
          
   Kernel_VA_Base : constant Unsigned_64 := 16#FFFF_FFFC_0000_0000#;

   procedure Kmain is
      Ptrs     : array (1 .. 300) of System.Address;
      Big_Obj  : System.Address;
      RAM_Base : Unsigned_64;
      RAM_Size : Unsigned_64;
      RAM_End  : Unsigned_64;
      DTB_Ptr  : System.Address := System.Null_Address;
      DTB_Len  : Unsigned_64    := 0;
   begin
      UART.Put_String (Kernel_Version.Banner & " (Ada on ARMv8.0-A)" & ASCII.LF);

      if DTB.Boot_Info.Found /= 0 then
         RAM_Base := DTB.Boot_Info.RAM_Base;
         RAM_Size := DTB.Boot_Info.RAM_Size;
         DTB_Ptr  := To_Address (Integer_Address (DTB.Boot_Info.DTB_Addr));
         DTB_Len  := DTB.Boot_Info.DTB_Size;
         UART.Put_String ("DTB Addr       : "); UART.Put_Hex (DTB.Boot_Info.DTB_Addr); UART.Put_Char (ASCII.LF);
         UART.Put_String ("DTB Size       : "); UART.Put_Hex (DTB.Boot_Info.DTB_Size); UART.Put_Char (ASCII.LF);
         UART.Put_String ("DTB RAM Base   : "); UART.Put_Hex (RAM_Base); UART.Put_Char (ASCII.LF);
         UART.Put_String ("DTB RAM Size   : "); UART.Put_Hex (RAM_Size); UART.Put_Char (ASCII.LF);
      else
         RAM_Base := 16#4000_0000#;
         RAM_Size := 16#0800_0000#;
         UART.Put_String ("DTB parse failed; falling back to 128 MiB" & ASCII.LF);
      end if;

      RAM_End := RAM_Base + RAM_Size;
      Heap.Init
        (Kernel_End'Address,
         To_Address (Integer_Address (RAM_End + Kernel_VA_Base)));
         
      if DTB.Boot_Info.Found /= 0 then
         CPU_Topology.Init_From_DTB (DTB_Ptr, DTB_Len);
      end if;

      if MMU.Init (RAM_Base, RAM_Size) then
         UART.Put_String ("MMU tables     : ");
         UART.Put_Hex (MMU.Tables_Allocated);
         UART.Put_Char (ASCII.LF);
      else
         UART.Put_String ("MMU init failed" & ASCII.LF);
      end if;

      Slab.Init;

      UART.Put_String ("Initial gap    : "); UART.Put_Hex (Heap.Gap_Bytes); UART.Put_Char (ASCII.LF);

      -- 1. Exceed the old 256-entry ceiling on Low_Heap
      for I in Ptrs'Range loop
         Ptrs (I) := Heap.Alloc (Heap.Low_Heap, 4096);
      end loop;

      UART.Put_String ("300 blks ents  : "); UART.Put_Hex (Heap.Entry_Count (Heap.Low_Heap)); UART.Put_Char (ASCII.LF);
      UART.Put_String ("300 blks meta  : "); UART.Put_Hex (Heap.Meta_Bytes (Heap.Low_Heap));  UART.Put_Char (ASCII.LF);

      -- Free evens first (checkerboard), then odds (coalesce + reclaim meta page)
      for I in Ptrs'Range loop
         if I mod 2 = 0 then
            Heap.Free (Ptrs (I));
         end if;
      end loop;
      for I in Ptrs'Range loop
         if I mod 2 = 1 then
            Heap.Free (Ptrs (I));
         end if;
      end loop;

      UART.Put_String ("Post-300 ents  : "); UART.Put_Hex (Heap.Entry_Count (Heap.Low_Heap)); UART.Put_Char (ASCII.LF);
      UART.Put_String ("Post-300 meta  : "); UART.Put_Hex (Heap.Meta_Bytes (Heap.Low_Heap));  UART.Put_Char (ASCII.LF);
      UART.Put_String ("Post-300 gap   : "); UART.Put_Hex (Heap.Gap_Bytes);                  UART.Put_Char (ASCII.LF);

      -- 2. Pack 200 x 32-byte objects into 2 slab pages (8 KB vs 800 KB) + passthrough
      for I in 1 .. 200 loop
         Ptrs (I) := Slab.Alloc (32);
      end loop;
      Big_Obj := Slab.Alloc (3000);

      UART.Put_String ("Slab pages     : "); UART.Put_Hex (Slab.Active_Slabs);               UART.Put_Char (ASCII.LF);
      UART.Put_String ("Slab objects   : "); UART.Put_Hex (Slab.Active_Objects);             UART.Put_Char (ASCII.LF);
      UART.Put_String ("Low heap used  : "); UART.Put_Hex (Heap.Used_Bytes (Heap.Low_Heap)); UART.Put_Char (ASCII.LF);

      for I in 1 .. 200 loop
         Slab.Free (Ptrs (I));
      end loop;
      Slab.Free (Big_Obj);

      UART.Put_String ("Post-slab objs : "); UART.Put_Hex (Slab.Active_Objects);             UART.Put_Char (ASCII.LF);
      UART.Put_String ("Restored gap   : "); UART.Put_Hex (Heap.Gap_Bytes);                  UART.Put_Char (ASCII.LF);

      -- 3. Initialize SWKT and run boot smoke test before unmasking timer IRQs
      if SWKT.Init_Boot_System
        (DTB_Ptr, DTB_Len, Stack_Bottom_Sym'Address, Stack_Top_Sym'Address)
      then
         UART.Put_String ("SWKT CPUs      : ");
         UART.Put_Hex (Unsigned_64 (SWKT.CPU_Count));
         UART.Put_Char (ASCII.LF);

         SWKT_Test.Run;
         VFS.Init;
         VFS_Test.Run;
         -- Syscall_Test.Run;
         if not Shell_Boot.Install then
            UART.Put_String ("[SHELL] install skipped" & ASCII.LF);
         end if;
      else
         UART.Put_String ("SWKT init failed" & ASCII.LF);
      end if;
      
      declare
         H : constant SWKT_Types.Task_Handle :=
           EL0_Entry.Spawn_EL0_Path ("R/programs/base/shell", 0, 0);
         pragma Unreferenced (H);
      begin
         null;
      end;
      
      GIC.Init;
      GIC.Enable_IRQ (Timer.Timer_INTID);
      UART.Flush_RX;
      UART.Enable_RX_IRQ;
      GIC.Enable_IRQ (UART.UART0_INTID);
      Timer.Init;
      
      if Heap_Arenas.Init (SWKT.CPU_Count) then
         Log_Ring.Init (SWKT.CPU_Count);
         SMP.Start_Secondary_CPUs (SWKT.CPU_Count);
      else
         UART.Put_String ("Heap_Arenas init failed" & ASCII.LF);
      end if;
      
      Asm ("msr daifclr, #2", Volatile => True);

      loop
         SWKT.Idle_Once;
      end loop;
   end Kmain;
end Kernel;
