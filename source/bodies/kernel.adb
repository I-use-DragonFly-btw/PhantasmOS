with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;
with DTB;
with GIC;
with Heap;
with Slab;
with MMU;
with Timer;
with UART;

package body Kernel is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;

   Kernel_End : Character
     with Import,
          Convention    => C,
          External_Name => "__kernel_end";

   procedure Kmain is
      Ptrs    : array (1 .. 300) of System.Address;
      Big_Obj : System.Address;
      RAM_Base : Unsigned_64;
      RAM_Size : Unsigned_64;
      RAM_End  : Unsigned_64;
   begin
      UART.Put_String ("Hello from Ada on ARMv8.0-A!" & ASCII.LF);

      if DTB.Boot_Info.Found /= 0 then
         RAM_Base := DTB.Boot_Info.RAM_Base;
         RAM_Size := DTB.Boot_Info.RAM_Size;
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
      Heap.Init (Kernel_End'Address, To_Address (Integer_Address (RAM_End)));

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

      

      GIC.Init;
      GIC.Enable_IRQ (Timer.Timer_INTID);
      Timer.Init;
      Asm ("msr daifclr, #2", Volatile => True);

      loop
         Asm ("wfi", Volatile => True);
      end loop;
   end Kmain;
end Kernel;
