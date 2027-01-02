with Diagnostics;
with Heap;
with Heap_Arenas;
with Interfaces;
with Per_CPU;
with System;
with System.Machine_Code;
with System.Storage_Elements;

package body Slab is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;

   Max_CPUs       : constant := 8;
   Page_Mask      : constant Unsigned_64 := Heap.Page_Size - 1;
   Num_Classes    : constant := 8; -- 16, 32, 64, 128, 256, 512, 1024, 2048 B
   Descs_Per_Page : constant := 63;

   subtype Class_ID is Positive range 1 .. Num_Classes;

   type Bitmap_Array is array (0 .. 3) of Unsigned_64; -- Up to 256 slots (16 B slab)

   type Slab_Desc is record
      Page_Base  : Unsigned_64;
      Next       : Unsigned_64;
      Prev       : Unsigned_64;
      Bitmap     : Bitmap_Array;
      Class_Idx  : Unsigned_16; -- 0 = unused descriptor; 1 .. 8 = active class
      Used_Count : Unsigned_16;
      Heap_Tag   : Unsigned_32; -- Heap.Heap_ID'Pos
   end record
     with Alignment => 8;

   type Desc_Array is array (1 .. Descs_Per_Page) of Slab_Desc;

   type Slab_Meta_Page is record
      Next  : Unsigned_64;
      Prev  : Unsigned_64;
      Used  : Natural;
      Pad   : Unsigned_32;
      Descs : Desc_Array;
   end record
     with Alignment => 8;

   pragma Compile_Time_Error
     (Slab_Desc'Size > 64 * 8,
      "Slab_Desc exceeds 64 bytes");
   pragma Compile_Time_Error
     (Slab_Meta_Page'Size > 4096 * 8,
      "Slab_Meta_Page exceeds 4 KB");

   type Class_Heads is array (Heap.Heap_ID, Class_ID) of Unsigned_64;

   type CPU_Slab_State is record
      Head_Meta_Page : Slab_Meta_Page;
      Head_Meta_Addr : Unsigned_64;
      Meta_Head      : Unsigned_64;
      Meta_Tail      : Unsigned_64;
      Meta_Pages     : Unsigned_64;
      Classes        : Class_Heads;
   end record
     with Alignment => 64;

   States      : array (0 .. Max_CPUs - 1) of CPU_Slab_State;
   Initialized : Boolean;

   function My_CPU_Idx return Natural is
      TPIDR : Unsigned_64;
      ID    : Natural;
   begin
      Asm ("mrs %0, tpidr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", TPIDR),
           Volatile => True);

      if TPIDR = 0 then
         return 0;
      end if;

      ID := Natural (Per_CPU.My_CPU_ID);
      if ID < Max_CPUs then
         return ID;
      end if;
      return 0;
   end My_CPU_Idx;

   function Mask_IRQs return Unsigned_64 is
      Saved : Unsigned_64;
   begin
      Asm ("mrs %0, daif",
           Outputs  => Unsigned_64'Asm_Output ("=r", Saved),
           Volatile => True);
      Asm ("msr daifset, #0xf", Volatile => True);
      return Saved;
   end Mask_IRQs;

   procedure Restore_IRQs (Saved : Unsigned_64) is
   begin
      Asm ("msr daif, %0",
           Inputs   => Unsigned_64'Asm_Input ("r", Saved),
           Volatile => True);
   end Restore_IRQs;

   function Pick_Class (Bytes : Unsigned_64) return Natural is
   begin
      if Bytes <= 16 then
         return 1;
      elsif Bytes <= 32 then
         return 2;
      elsif Bytes <= 64 then
         return 3;
      elsif Bytes <= 128 then
         return 4;
      elsif Bytes <= 256 then
         return 5;
      elsif Bytes <= 512 then
         return 6;
      elsif Bytes <= 1024 then
         return 7;
      elsif Bytes <= 2048 then
         return 8;
      else
         return 0;
      end if;
   end Pick_Class;

   function Obj_Size_Of (C : Class_ID) return Unsigned_64 is
   begin
      return Shift_Left (Unsigned_64 (1), C + 3);
   end Obj_Size_Of;

   function Max_Slots_Of (C : Class_ID) return Positive is
   begin
      return Positive (Shift_Right (Heap.Page_Size, C + 3));
   end Max_Slots_Of;

   procedure Init is
   begin
      for CPU in 0 .. Max_CPUs - 1 loop
         States (CPU).Head_Meta_Addr      :=
           Unsigned_64 (To_Integer (States (CPU).Head_Meta_Page'Address));
         States (CPU).Head_Meta_Page.Next := 0;
         States (CPU).Head_Meta_Page.Prev := 0;
         States (CPU).Head_Meta_Page.Used := 0;
         States (CPU).Head_Meta_Page.Pad  := 0;

         for I in 1 .. Descs_Per_Page loop
            States (CPU).Head_Meta_Page.Descs (I).Class_Idx := 0;
            States (CPU).Head_Meta_Page.Descs (I).Page_Base := 0;
         end loop;

         States (CPU).Meta_Head  := States (CPU).Head_Meta_Addr;
         States (CPU).Meta_Tail  := States (CPU).Head_Meta_Addr;
         States (CPU).Meta_Pages := 1;

         for H in Heap.Heap_ID loop
            for C in Class_ID loop
               States (CPU).Classes (H, C) := 0;
            end loop;
         end loop;
      end loop;

      Initialized := True;
   end Init;

   function Alloc_Desc (S : in out CPU_Slab_State; C : Class_ID) return Unsigned_64 is
      Cur      : Unsigned_64 := S.Meta_Head;
      New_Addr : System.Address;
      New_Val  : Unsigned_64;
   begin
      while Cur /= 0 loop
         declare
            MP : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (Cur));
         begin
            if MP.Used < Descs_Per_Page then
               for I in 1 .. Descs_Per_Page loop
                  if MP.Descs (I).Class_Idx = 0 then
                     MP.Descs (I).Class_Idx := Unsigned_16 (C);
                     MP.Used                := MP.Used + 1;
                     return Unsigned_64 (To_Integer (MP.Descs (I)'Address));
                  end if;
               end loop;
            end if;
            Cur := MP.Next;
         end;
      end loop;

      -- No spare descriptor left; allocate a new 4 KB metadata page from local arena
      New_Addr := Heap_Arenas.Alloc (Heap.Page_Size);
      if New_Addr = System.Null_Address then
         return 0;
      end if;
      New_Val := Unsigned_64 (To_Integer (New_Addr));

      declare
         Old_T : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (S.Meta_Tail));
         New_T : Slab_Meta_Page with Import, Address => New_Addr;
      begin
         Old_T.Next := New_Val;
         New_T.Next := 0;
         New_T.Prev := S.Meta_Tail;
         New_T.Used := 1;
         New_T.Pad  := 0;

         for I in 1 .. Descs_Per_Page loop
            New_T.Descs (I).Class_Idx := 0;
            New_T.Descs (I).Page_Base := 0;
         end loop;

         New_T.Descs (1).Class_Idx := Unsigned_16 (C);
         S.Meta_Tail               := New_Val;
         S.Meta_Pages              := S.Meta_Pages + 1;
         return Unsigned_64 (To_Integer (New_T.Descs (1)'Address));
      end;
   end Alloc_Desc;

   function Claim_Free_Slot (Desc_Addr : Unsigned_64; C : Class_ID) return System.Address is
      D     : Slab_Desc with Import, Address => To_Address (Integer_Address (Desc_Addr));
      Max_S : constant Positive := Max_Slots_Of (C);
      Word  : Natural;
      Bit   : Natural;
      Mask  : Unsigned_64;
   begin
      if Natural (D.Used_Count) >= Max_S then
         return System.Null_Address;
      end if;

      for Slot in 0 .. Max_S - 1 loop
         Word := Slot / 64;
         Bit  := Slot mod 64;
         Mask := Shift_Left (Unsigned_64 (1), Bit);
         if (D.Bitmap (Word) and Mask) = 0 then
            D.Bitmap (Word) := D.Bitmap (Word) or Mask;
            D.Used_Count    := D.Used_Count + 1;
            return To_Address
              (Integer_Address (D.Page_Base + Unsigned_64 (Slot) * Obj_Size_Of (C)));
         end if;
      end loop;

      return System.Null_Address;
   end Claim_Free_Slot;

   procedure Unlink_Desc
     (S         : in out CPU_Slab_State;
      Which     : Heap.Heap_ID;
      C         : Class_ID;
      Desc_Addr : Unsigned_64)
   is
      D : Slab_Desc with Import, Address => To_Address (Integer_Address (Desc_Addr));
   begin
      if D.Prev /= 0 then
         declare
            P : Slab_Desc with Import, Address => To_Address (Integer_Address (D.Prev));
         begin
            P.Next := D.Next;
         end;
      else
         S.Classes (Which, C) := D.Next;
      end if;

      if D.Next /= 0 then
         declare
            N : Slab_Desc with Import, Address => To_Address (Integer_Address (D.Next));
         begin
            N.Prev := D.Prev;
         end;
      end if;

      D.Prev := 0;
      D.Next := 0;
   end Unlink_Desc;

   procedure Unlink_Meta_Page (S : in out CPU_Slab_State; MP_Addr : Unsigned_64) is
      MP : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (MP_Addr));
   begin
      if MP.Prev /= 0 then
         declare
            P : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (MP.Prev));
         begin
            P.Next := MP.Next;
         end;
      else
         S.Meta_Head := MP.Next;
      end if;

      if MP.Next /= 0 then
         declare
            N : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (MP.Next));
         begin
            N.Prev := MP.Prev;
         end;
      else
         S.Meta_Tail := MP.Prev;
      end if;

      S.Meta_Pages := S.Meta_Pages - 1;
   end Unlink_Meta_Page;

   function Alloc
     (Bytes : Unsigned_64;
      Which : Heap.Heap_ID := Heap.Low_Heap) return System.Address
   is
      Saved     : constant Unsigned_64 := Mask_IRQs;
      Idx       : constant Natural     := My_CPU_Idx;
      Cls       : Natural;
      Cur       : Unsigned_64;
      Res       : System.Address;
      New_Page  : System.Address;
      Desc_Addr : Unsigned_64;
   begin
      if not Initialized then
         Diagnostics.Frown ("SLAB_NOT_INIT", Bytes, "Slab.Init not called");
         Restore_IRQs (Saved);
         return System.Null_Address;
      end if;

      if Bytes = 0 then
         Restore_IRQs (Saved);
         return System.Null_Address;
      end if;

      Cls := Pick_Class (Bytes);
      if Cls = 0 then
         Res := Heap_Arenas.Alloc (Bytes);
         Restore_IRQs (Saved);
         return Res;
      end if;

      -- 1. Try existing slab pages in this CPU's size class
      Cur := States (Idx).Classes (Which, Cls);
      while Cur /= 0 loop
         Res := Claim_Free_Slot (Cur, Cls);
         if Res /= System.Null_Address then
            Restore_IRQs (Saved);
            return Res;
         end if;
         declare
            D : Slab_Desc with Import, Address => To_Address (Integer_Address (Cur));
         begin
            Cur := D.Next;
         end;
      end loop;

      -- 2. Allocate a fresh 4 KB backing page from this CPU's arena
      New_Page := Heap_Arenas.Alloc (Heap.Page_Size);
      if New_Page = System.Null_Address then
         Restore_IRQs (Saved);
         return System.Null_Address;
      end if;

      Desc_Addr := Alloc_Desc (States (Idx), Cls);
      if Desc_Addr = 0 then
         Heap_Arenas.Free (New_Page);
         Restore_IRQs (Saved);
         return System.Null_Address;
      end if;

      declare
         D        : Slab_Desc with Import, Address => To_Address (Integer_Address (Desc_Addr));
         Old_Head : constant Unsigned_64 := States (Idx).Classes (Which, Cls);
      begin
         D.Page_Base  := Unsigned_64 (To_Integer (New_Page));
         D.Prev       := 0;
         D.Next       := Old_Head;
         D.Bitmap     := (0 => 1, others => 0); -- Claim slot 0 immediately
         D.Class_Idx  := Unsigned_16 (Cls);
         D.Used_Count := 1;
         D.Heap_Tag   := Unsigned_32 (Heap.Heap_ID'Pos (Which));

         if Old_Head /= 0 then
            declare
               OH : Slab_Desc with Import, Address => To_Address (Integer_Address (Old_Head));
            begin
               OH.Prev := Desc_Addr;
            end;
         end if;

         States (Idx).Classes (Which, Cls) := Desc_Addr;
      end;

      Restore_IRQs (Saved);
      return New_Page;
   end Alloc;

   procedure Free (Addr : System.Address) is
      Saved     : constant Unsigned_64 := Mask_IRQs;
      Idx       : constant Natural     := My_CPU_Idx;
      Addr_Val  : constant Unsigned_64 := Unsigned_64 (To_Integer (Addr));
      Page_Base : constant Unsigned_64 := Addr_Val and (not Page_Mask);
      Cur       : Unsigned_64;
      Offset    : Unsigned_64;
      Obj_Size  : Unsigned_64;
      Slot      : Natural;
      Word      : Natural;
      Bit       : Natural;
      Mask      : Unsigned_64;
      Cls       : Class_ID;
      Owner     : Heap.Heap_ID;
      Desc_Addr : Unsigned_64;
      Free_Page : Unsigned_64;
   begin
      if not Initialized then
         Diagnostics.Frown ("SLAB_NOT_INIT", Addr_Val, "Slab.Init not called");
         Restore_IRQs (Saved);
         return;
      end if;

      if Addr = System.Null_Address then
         Restore_IRQs (Saved);
         return;
      end if;

      Cur := States (Idx).Meta_Head;
      while Cur /= 0 loop
         declare
            MP : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (Cur));
         begin
            for I in 1 .. Descs_Per_Page loop
               if MP.Descs (I).Class_Idx /= 0 and then MP.Descs (I).Page_Base = Page_Base then
                  Cls      := Class_ID (MP.Descs (I).Class_Idx);
                  Obj_Size := Obj_Size_Of (Cls);
                  Offset   := Addr_Val - Page_Base;

                  if (Offset and (Obj_Size - 1)) /= 0 then
                     Diagnostics.Frown ("SLAB_UNALIGNED_FREE", Addr_Val, "Pointer not aligned to slab slot");
                     Restore_IRQs (Saved);
                     return;
                  end if;

                  Slot := Natural (Offset / Obj_Size);
                  Word := Slot / 64;
                  Bit  := Slot mod 64;
                  Mask := Shift_Left (Unsigned_64 (1), Bit);

                  if (MP.Descs (I).Bitmap (Word) and Mask) = 0 then
                     Diagnostics.Frown ("SLAB_DOUBLE_FREE", Addr_Val, "Slab slot already free");
                     Restore_IRQs (Saved);
                     return;
                  end if;

                  MP.Descs (I).Bitmap (Word) := MP.Descs (I).Bitmap (Word) and (not Mask);
                  MP.Descs (I).Used_Count    := MP.Descs (I).Used_Count - 1;

                  if MP.Descs (I).Used_Count = 0 then
                     Desc_Addr := Unsigned_64 (To_Integer (MP.Descs (I)'Address));
                     Owner     := Heap.Heap_ID'Val (Natural (MP.Descs (I).Heap_Tag));
                     Free_Page := MP.Descs (I).Page_Base;

                     Unlink_Desc (States (Idx), Owner, Cls, Desc_Addr);
                     MP.Descs (I).Class_Idx := 0;
                     MP.Descs (I).Page_Base := 0;
                     MP.Used                := MP.Used - 1;

                     Heap_Arenas.Free (To_Address (Integer_Address (Free_Page)));

                     if MP.Used = 0 and then Cur /= States (Idx).Head_Meta_Addr then
                        Unlink_Meta_Page (States (Idx), Cur);
                        Heap_Arenas.Free (To_Address (Integer_Address (Cur)));
                     end if;
                  end if;

                  Restore_IRQs (Saved);
                  return;
               end if;
            end loop;
            Cur := MP.Next;
         end;
      end loop;

      -- Not a slab page on this core; delegate to Heap_Arenas (> 2048 B or cross-core free)
      Heap_Arenas.Free (Addr);
      Restore_IRQs (Saved);
   end Free;

   function Active_Slabs return Unsigned_64 is
      Total : Unsigned_64 := 0;
      Cur   : Unsigned_64;
      Saved : constant Unsigned_64 := Mask_IRQs;
   begin
      if not Initialized then
         Restore_IRQs (Saved);
         return 0;
      end if;

      for CPU in 0 .. Max_CPUs - 1 loop
         Cur := States (CPU).Meta_Head;
         while Cur /= 0 loop
            declare
               MP : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (Cur));
            begin
               Total := Total + Unsigned_64 (MP.Used);
               Cur   := MP.Next;
            end;
         end loop;
      end loop;

      Restore_IRQs (Saved);
      return Total;
   end Active_Slabs;

   function Active_Objects return Unsigned_64 is
      Total : Unsigned_64 := 0;
      Cur   : Unsigned_64;
      Saved : constant Unsigned_64 := Mask_IRQs;
   begin
      if not Initialized then
         Restore_IRQs (Saved);
         return 0;
      end if;

      for CPU in 0 .. Max_CPUs - 1 loop
         Cur := States (CPU).Meta_Head;
         while Cur /= 0 loop
            declare
               MP : Slab_Meta_Page with Import, Address => To_Address (Integer_Address (Cur));
            begin
               for I in 1 .. Descs_Per_Page loop
                  if MP.Descs (I).Class_Idx /= 0 then
                     Total := Total + Unsigned_64 (MP.Descs (I).Used_Count);
                  end if;
               end loop;
               Cur := MP.Next;
            end;
         end loop;
      end loop;

      Restore_IRQs (Saved);
      return Total;
   end Active_Objects;

   function Meta_Bytes return Unsigned_64 is
      Saved : constant Unsigned_64 := Mask_IRQs;
      Res   : Unsigned_64 := 0;
   begin
      if not Initialized then
         Restore_IRQs (Saved);
         return 0;
      end if;

      for CPU in 0 .. Max_CPUs - 1 loop
         Res := Res + (States (CPU).Meta_Pages - 1) * Heap.Page_Size;
      end loop;

      Restore_IRQs (Saved);
      return Res;
   end Meta_Bytes;
end Slab;
