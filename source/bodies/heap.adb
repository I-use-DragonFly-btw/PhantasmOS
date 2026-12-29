with Diagnostics;
with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;

package body Heap is
   use Interfaces;
   use System;
   use System.Machine_Code;
   use System.Storage_Elements;

   Page_Mask        : constant Unsigned_64 := Page_Size - 1;
   Entries_Per_Page : constant := 169;

   type Block_State is (State_Free, State_Used, State_Meta);

   type Block_Entry is record
      Base  : Unsigned_64;
      Size  : Unsigned_64;
      State : Block_State;
   end record;

   type Entry_Array is array (1 .. Entries_Per_Page) of Block_Entry;

   type Desc_Page is record
      Next    : Unsigned_64; -- Next Desc_Page address (0 = none)
      Prev    : Unsigned_64; -- Prev Desc_Page address (0 = none)
      Count   : Natural;
      Pad     : Unsigned_32;
      Entries : Entry_Array;
   end record
     with Alignment => 8;

   pragma Compile_Time_Error
     (Desc_Page'Size > 4096 * 8,
      "Desc_Page exceeds 4 KB");

   type Heap_State is record
      Head  : Unsigned_64;
      Tail  : Unsigned_64;
      Total : Unsigned_64;
      Pages : Unsigned_64;
   end record;

   Low_Head_Page   : Desc_Page;
   High_Head_Page  : Desc_Page;
   Low_Heap_State  : Heap_State;
   High_Heap_State : Heap_State;

   Low_Start     : Unsigned_64 := 0;
   Low_Frontier  : Unsigned_64 := 0;
   High_Frontier : Unsigned_64 := 0;
   High_Start    : Unsigned_64 := 0;
   Initialized   : Boolean     := False;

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

   function Align_Down (Val : Unsigned_64) return Unsigned_64 is
   begin
      return Val and (not Page_Mask);
   end Align_Down;

   function Align_Up (Val : Unsigned_64) return Unsigned_64 is
   begin
      if Val = 0 or else Val > Unsigned_64'Last - Page_Mask then
         return 0;
      end if;
      return (Val + Page_Mask) and (not Page_Mask);
   end Align_Up;

   function Has_Free_Slot (H : Heap_State) return Boolean is
      T : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
   begin
      return T.Count < Entries_Per_Page;
   end Has_Free_Slot;

   procedure Append_Entry (H : in out Heap_State; E : Block_Entry) is
      T : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
   begin
      T.Count := T.Count + 1;
      T.Entries (T.Count) := E;
      H.Total := H.Total + 1;
   end Append_Entry;

   function Grow_Meta_Page (H : in out Heap_State; Which : Heap_ID) return Boolean is
      Meta_Addr : Unsigned_64;
   begin
      if High_Frontier - Low_Frontier < Page_Size then
         return False;
      end if;

      if Which = Low_Heap then
         Meta_Addr    := Low_Frontier;
         Low_Frontier := Low_Frontier + Page_Size;
      else
         High_Frontier := High_Frontier - Page_Size;
         Meta_Addr     := High_Frontier;
      end if;

      declare
         Old_Tail : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
         New_Tail : Desc_Page with Import, Address => To_Address (Integer_Address (Meta_Addr));
      begin
         Old_Tail.Next        := Meta_Addr;
         New_Tail.Next        := 0;
         New_Tail.Prev        := H.Tail;
         New_Tail.Count       := 1;
         New_Tail.Pad         := 0;
         New_Tail.Entries (1) := (Base => Meta_Addr, Size => Page_Size, State => State_Meta);
      end;

      H.Tail  := Meta_Addr;
      H.Total := H.Total + 1;
      H.Pages := H.Pages + 1;
      return True;
   end Grow_Meta_Page;

   procedure Locate
     (H          : Heap_State;
      Global_Idx : Unsigned_64;
      Page_Addr  : out Unsigned_64;
      Slot       : out Positive)
   is
      Cur     : Unsigned_64 := H.Head;
      Rem_Idx : Unsigned_64 := Global_Idx;
   begin
      Page_Addr := 0;
      Slot      := 1;

      while Cur /= 0 loop
         declare
            P : Desc_Page with Import, Address => To_Address (Integer_Address (Cur));
         begin
            if Rem_Idx <= Unsigned_64 (P.Count) then
               Page_Addr := Cur;
               Slot      := Positive (Rem_Idx);
               return;
            end if;
            Rem_Idx := Rem_Idx - Unsigned_64 (P.Count);
            Cur     := P.Next;
         end;
      end loop;

      Diagnostics.Panic ("HEAP_META_CORRUPT", Global_Idx, "Descriptor index out of range");
   end Locate;

   procedure Insert_At
     (H                : in out Heap_State;
      Target_Page_Addr : Unsigned_64;
      Target_Slot      : Positive;
      E                : Block_Entry)
   is
      Cur : Unsigned_64;
   begin
      if Target_Page_Addr = H.Tail then
         declare
            T : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
         begin
            for J in reverse Target_Slot + 1 .. T.Count + 1 loop
               T.Entries (J) := T.Entries (J - 1);
            end loop;
            T.Entries (Target_Slot) := E;
            T.Count                 := T.Count + 1;
         end;
      else
         declare
            T    : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
            Prev : Desc_Page with Import, Address => To_Address (Integer_Address (T.Prev));
         begin
            for J in reverse 2 .. T.Count + 1 loop
               T.Entries (J) := T.Entries (J - 1);
            end loop;
            T.Entries (1) := Prev.Entries (Entries_Per_Page);
            T.Count       := T.Count + 1;
            Cur           := T.Prev;
         end;

         while Cur /= Target_Page_Addr loop
            declare
               C    : Desc_Page with Import, Address => To_Address (Integer_Address (Cur));
               Prev : Desc_Page with Import, Address => To_Address (Integer_Address (C.Prev));
            begin
               for J in reverse 2 .. Entries_Per_Page loop
                  C.Entries (J) := C.Entries (J - 1);
               end loop;
               C.Entries (1) := Prev.Entries (Entries_Per_Page);
               Cur           := C.Prev;
            end;
         end loop;

         declare
            T : Desc_Page with Import, Address => To_Address (Integer_Address (Target_Page_Addr));
         begin
            for J in reverse Target_Slot + 1 .. Entries_Per_Page loop
               T.Entries (J) := T.Entries (J - 1);
            end loop;
            T.Entries (Target_Slot) := E;
         end;
      end if;

      H.Total := H.Total + 1;
   end Insert_At;

   procedure Remove_At
     (H                : in out Heap_State;
      Target_Page_Addr : Unsigned_64;
      Target_Slot      : Positive;
      Dead_Meta        : out Unsigned_64)
   is
      Cur       : Unsigned_64;
      Next_Addr : Unsigned_64;
   begin
      Dead_Meta := 0;

      if Target_Page_Addr = H.Tail then
         declare
            T : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
         begin
            for J in Target_Slot .. T.Count - 1 loop
               T.Entries (J) := T.Entries (J + 1);
            end loop;
            T.Count := T.Count - 1;
         end;
      else
         declare
            T : Desc_Page with Import, Address => To_Address (Integer_Address (Target_Page_Addr));
         begin
            for J in Target_Slot .. Entries_Per_Page - 1 loop
               T.Entries (J) := T.Entries (J + 1);
            end loop;
         end;

         Cur := Target_Page_Addr;
         while Cur /= H.Tail loop
            declare
               C : Desc_Page with Import, Address => To_Address (Integer_Address (Cur));
            begin
               Next_Addr := C.Next;
               declare
                  N : Desc_Page with Import, Address => To_Address (Integer_Address (Next_Addr));
               begin
                  C.Entries (Entries_Per_Page) := N.Entries (1);
                  if Next_Addr = H.Tail then
                     for J in 1 .. N.Count - 1 loop
                        N.Entries (J) := N.Entries (J + 1);
                     end loop;
                     N.Count := N.Count - 1;
                  else
                     for J in 1 .. Entries_Per_Page - 1 loop
                        N.Entries (J) := N.Entries (J + 1);
                     end loop;
                  end if;
               end;
            end;
            Cur := Next_Addr;
         end loop;
      end if;

      H.Total := H.Total - 1;

      declare
         T : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
      begin
         if T.Count = 0 and then H.Tail /= H.Head then
            Dead_Meta := H.Tail;
            H.Tail    := T.Prev;
            H.Pages   := H.Pages - 1;
            declare
               New_T : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
            begin
               New_T.Next := 0;
            end;
         end if;
      end;
   end Remove_At;

   procedure Init
     (Pool_Start : System.Address;
      Pool_End   : System.Address)
   is
      Raw_Start : constant Unsigned_64 := Unsigned_64 (To_Integer (Pool_Start));
      Raw_End   : constant Unsigned_64 := Unsigned_64 (To_Integer (Pool_End));
      Aligned_S : constant Unsigned_64 := Align_Up (Raw_Start);
      Aligned_E : constant Unsigned_64 := Align_Down (Raw_End);
      Low_Head  : constant Unsigned_64 := Unsigned_64 (To_Integer (Low_Head_Page'Address));
      High_Head : constant Unsigned_64 := Unsigned_64 (To_Integer (High_Head_Page'Address));
   begin
      if Raw_Start /= 0 and then Aligned_S = 0 then
         Diagnostics.Panic ("HEAP_START_OVERFLOW", Raw_Start, "Pool_Start overflowed 4 KB alignment");
      end if;

      if Aligned_S >= Aligned_E then
         Diagnostics.Panic ("HEAP_BAD_RANGE", Raw_End, "Pool_Start must precede Pool_End after 4 KB align");
      end if;

      Low_Start     := Aligned_S;
      Low_Frontier  := Aligned_S;
      High_Frontier := Aligned_E;
      High_Start    := Aligned_E;

      Low_Head_Page.Next  := 0;
      Low_Head_Page.Prev  := 0;
      Low_Head_Page.Count := 0;
      Low_Head_Page.Pad   := 0;

      High_Head_Page.Next  := 0;
      High_Head_Page.Prev  := 0;
      High_Head_Page.Count := 0;
      High_Head_Page.Pad   := 0;

      Low_Heap_State  := (Head => Low_Head,  Tail => Low_Head,  Total => 0, Pages => 1);
      High_Heap_State := (Head => High_Head, Tail => High_Head, Total => 0, Pages => 1);
      Initialized     := True;
   end Init;

   function Alloc_From_Heap
     (H     : in out Heap_State;
      Which : Heap_ID;
      Need  : Unsigned_64) return System.Address
   is
      Cur       : Unsigned_64 := H.Head;
      Old_Base  : Unsigned_64;
      Old_Size  : Unsigned_64;
      New_Base  : Unsigned_64;
      Ret_Base  : Unsigned_64;
      Rem_Entry : Block_Entry;
      Gap       : Unsigned_64;
   begin
      -- 1. First-fit reuse of freed blocks
      while Cur /= 0 loop
         declare
            P : Desc_Page with Import, Address => To_Address (Integer_Address (Cur));
         begin
            for S in 1 .. P.Count loop
               if P.Entries (S).State = State_Free then
                  if P.Entries (S).Size = Need then
                     P.Entries (S).State := State_Used;
                     return To_Address (Integer_Address (P.Entries (S).Base));
                  elsif P.Entries (S).Size > Need then
                     if Has_Free_Slot (H) or else Grow_Meta_Page (H, Which) then
                        Old_Base := P.Entries (S).Base;
                        Old_Size := P.Entries (S).Size;

                        if Which = Low_Heap then
                           Ret_Base      := Old_Base;
                           P.Entries (S) := (Base => Ret_Base, Size => Need, State => State_Used);
                           Rem_Entry     := (Base => Old_Base + Need, Size => Old_Size - Need, State => State_Free);
                        else
                           Ret_Base      := Old_Base + (Old_Size - Need);
                           P.Entries (S) := (Base => Ret_Base, Size => Need, State => State_Used);
                           Rem_Entry     := (Base => Old_Base, Size => Old_Size - Need, State => State_Free);
                        end if;

                        if S < Entries_Per_Page then
                           Insert_At (H, Cur, S + 1, Rem_Entry);
                        else
                           Insert_At (H, P.Next, 1, Rem_Entry);
                        end if;

                        return To_Address (Integer_Address (Ret_Base));
                     end if;
                  end if;
               end if;
            end loop;
            Cur := P.Next;
         end;
      end loop;

      -- 2. Grow frontier into the shared gap (allocating a Desc_Page first if full)
      Gap := High_Frontier - Low_Frontier;
      if not Has_Free_Slot (H) then
         if Gap < Page_Size or else Need > Gap - Page_Size then
            return System.Null_Address;
         end if;
         if not Grow_Meta_Page (H, Which) then
            return System.Null_Address;
         end if;
      elsif Need > Gap then
         return System.Null_Address;
      end if;

      if Which = Low_Heap then
         New_Base     := Low_Frontier;
         Low_Frontier := Low_Frontier + Need;
      else
         High_Frontier := High_Frontier - Need;
         New_Base      := High_Frontier;
      end if;

      Append_Entry (H, (Base => New_Base, Size => Need, State => State_Used));
      return To_Address (Integer_Address (New_Base));
   end Alloc_From_Heap;

   function Alloc
     (Which : Heap_ID;
      Bytes : Unsigned_64) return System.Address
   is
      Need   : constant Unsigned_64 := Align_Up (Bytes);
      Saved  : Unsigned_64;
      Result : System.Address;
   begin
      Saved := Mask_IRQs;

      if not Initialized then
         Diagnostics.Frown ("HEAP_NOT_INIT", Bytes, "Heap.Init not called");
         Restore_IRQs (Saved);
         return System.Null_Address;
      end if;

      if Need = 0 then
         Restore_IRQs (Saved);
         return System.Null_Address;
      end if;

      if Which = Low_Heap then
         Result := Alloc_From_Heap (Low_Heap_State, Low_Heap, Need);
      else
         Result := Alloc_From_Heap (High_Heap_State, High_Heap, Need);
      end if;

      Restore_IRQs (Saved);
      return Result;
   end Alloc;

   procedure Find_By_Base
     (H          : Heap_State;
      Addr_Val   : Unsigned_64;
      Found_Idx  : out Unsigned_64;
      Found_Page : out Unsigned_64;
      Found_Slot : out Positive)
   is
      Cur  : Unsigned_64 := H.Head;
      Base : Unsigned_64 := 0;
   begin
      Found_Idx  := 0;
      Found_Page := 0;
      Found_Slot := 1;

      while Cur /= 0 loop
         declare
            P : Desc_Page with Import, Address => To_Address (Integer_Address (Cur));
         begin
            for S in 1 .. P.Count loop
               if P.Entries (S).Base = Addr_Val then
                  Found_Idx  := Base + Unsigned_64 (S);
                  Found_Page := Cur;
                  Found_Slot := S;
                  return;
               end if;
            end loop;
            Base := Base + Unsigned_64 (P.Count);
            Cur  := P.Next;
         end;
      end loop;
   end Find_By_Base;

   procedure Free_In_Heap
     (H        : in out Heap_State;
      Which    : Heap_ID;
      Addr_Val : Unsigned_64)
   is
      Target_Addr    : Unsigned_64 := Addr_Val;
      Expected_State : Block_State := State_Used;
      Next_Dead      : Unsigned_64;
      Dead_Tmp       : Unsigned_64;
      Found_Idx      : Unsigned_64;
      Found_Page     : Unsigned_64;
      Found_Slot     : Positive;
      Nbr_Page       : Unsigned_64;
      Nbr_Slot       : Positive;
      Prev_Page      : Unsigned_64;
      Prev_Slot      : Positive;
      Cur_State      : Block_State;
      Found_Base     : Unsigned_64;
      Found_Size     : Unsigned_64;
   begin
      while Target_Addr /= 0 loop
         Next_Dead := 0;

         Find_By_Base (H, Target_Addr, Found_Idx, Found_Page, Found_Slot);

         if Found_Idx = 0 then
            if Expected_State = State_Used then
               Diagnostics.Frown ("HEAP_BAD_FREE", Target_Addr, "Unknown block base");
            else
               Diagnostics.Panic ("HEAP_META_CORRUPT", Target_Addr, "Missing metadata page entry");
            end if;
            return;
         end if;

         declare
            FP : Desc_Page with Import, Address => To_Address (Integer_Address (Found_Page));
         begin
            Cur_State := FP.Entries (Found_Slot).State;
            if Cur_State /= Expected_State then
               if Expected_State = State_Used then
                  if Cur_State = State_Free then
                     Diagnostics.Frown ("HEAP_DOUBLE_FREE", Target_Addr, "Block already free");
                  else
                     Diagnostics.Frown ("HEAP_BAD_FREE", Target_Addr, "Cannot free heap metadata page");
                  end if;
                  return;
               else
                  Diagnostics.Panic ("HEAP_META_CORRUPT", Target_Addr, "Unexpected metadata entry state");
               end if;
            end if;

            FP.Entries (Found_Slot).State := State_Free;
         end;

         -- Coalesce with neighbor toward frontier (Found_Idx + 1)
         if Found_Idx < H.Total then
            Locate (H, Found_Idx + 1, Nbr_Page, Nbr_Slot);
            declare
               NP : Desc_Page with Import, Address => To_Address (Integer_Address (Nbr_Page));
            begin
               if NP.Entries (Nbr_Slot).State = State_Free then
                  declare
                     FP : Desc_Page with Import, Address => To_Address (Integer_Address (Found_Page));
                  begin
                     if Which = High_Heap then
                        FP.Entries (Found_Slot).Base := NP.Entries (Nbr_Slot).Base;
                     end if;
                     FP.Entries (Found_Slot).Size :=
                       FP.Entries (Found_Slot).Size + NP.Entries (Nbr_Slot).Size;
                  end;
                  Remove_At (H, Nbr_Page, Nbr_Slot, Dead_Tmp);
                  if Dead_Tmp /= 0 then
                     Next_Dead := Dead_Tmp;
                  end if;
               end if;
            end;
         end if;

         -- Coalesce with neighbor toward start (Found_Idx - 1)
         if Found_Idx > 1 then
            Locate (H, Found_Idx - 1, Prev_Page, Prev_Slot);
            declare
               PP : Desc_Page with Import, Address => To_Address (Integer_Address (Prev_Page));
            begin
               if PP.Entries (Prev_Slot).State = State_Free then
                  declare
                     FP : Desc_Page with Import, Address => To_Address (Integer_Address (Found_Page));
                  begin
                     Found_Base := FP.Entries (Found_Slot).Base;
                     Found_Size := FP.Entries (Found_Slot).Size;
                  end;
                  if Which = High_Heap then
                     PP.Entries (Prev_Slot).Base := Found_Base;
                  end if;
                  PP.Entries (Prev_Slot).Size := PP.Entries (Prev_Slot).Size + Found_Size;
                  Remove_At (H, Found_Page, Found_Slot, Dead_Tmp);
                  if Dead_Tmp /= 0 then
                     Next_Dead := Dead_Tmp;
                  end if;
               end if;
            end;
         end if;

         -- Retract trailing free blocks back into the shared gap
         while H.Total > 0 loop
            declare
               T    : Desc_Page with Import, Address => To_Address (Integer_Address (H.Tail));
               Last : Positive;
            begin
               exit when T.Entries (T.Count).State /= State_Free;
               if Which = Low_Heap then
                  Low_Frontier := Low_Frontier - T.Entries (T.Count).Size;
               else
                  High_Frontier := High_Frontier + T.Entries (T.Count).Size;
               end if;
               Last := T.Count;
               Remove_At (H, H.Tail, Last, Dead_Tmp);
               if Dead_Tmp /= 0 then
                  Next_Dead := Dead_Tmp;
               end if;
            end;
         end loop;

         Target_Addr    := Next_Dead;
         Expected_State := State_Meta;
      end loop;
   end Free_In_Heap;

   procedure Free (Addr : System.Address) is
      Addr_Val : constant Unsigned_64 := Unsigned_64 (To_Integer (Addr));
      Saved    : Unsigned_64;
   begin
      Saved := Mask_IRQs;

      if not Initialized then
         Diagnostics.Frown ("HEAP_NOT_INIT", Addr_Val, "Heap.Init not called");
         Restore_IRQs (Saved);
         return;
      end if;

      if Addr = System.Null_Address then
         Restore_IRQs (Saved);
         return;
      end if;

      if (Addr_Val and Page_Mask) /= 0 then
         Diagnostics.Frown ("HEAP_UNALIGNED_FREE", Addr_Val, "Pointer not 4 KB aligned");
         Restore_IRQs (Saved);
         return;
      end if;

      if Addr_Val >= Low_Start and then Addr_Val < Low_Frontier then
         Free_In_Heap (Low_Heap_State, Low_Heap, Addr_Val);
      elsif Addr_Val >= High_Frontier and then Addr_Val < High_Start then
         Free_In_Heap (High_Heap_State, High_Heap, Addr_Val);
      else
         Diagnostics.Frown ("HEAP_BAD_FREE", Addr_Val, "Address outside allocated heaps");
      end if;

      Restore_IRQs (Saved);
   end Free;

   function Gap_Bytes return Unsigned_64 is
      Result : Unsigned_64;
      Saved  : constant Unsigned_64 := Mask_IRQs;
   begin
      if not Initialized then
         Restore_IRQs (Saved);
         return 0;
      end if;
      Result := High_Frontier - Low_Frontier;
      Restore_IRQs (Saved);
      return Result;
   end Gap_Bytes;

   function Used_Bytes (Which : Heap_ID) return Unsigned_64 is
      Total : Unsigned_64 := 0;
      Cur   : Unsigned_64;
      Saved : constant Unsigned_64 := Mask_IRQs;
   begin
      if not Initialized then
         Restore_IRQs (Saved);
         return 0;
      end if;

      Cur := (if Which = Low_Heap then Low_Heap_State.Head else High_Heap_State.Head);
      while Cur /= 0 loop
         declare
            P : Desc_Page with Import, Address => To_Address (Integer_Address (Cur));
         begin
            for S in 1 .. P.Count loop
               if P.Entries (S).State = State_Used then
                  Total := Total + P.Entries (S).Size;
               end if;
            end loop;
            Cur := P.Next;
         end;
      end loop;

      Restore_IRQs (Saved);
      return Total;
   end Used_Bytes;

   function Meta_Bytes (Which : Heap_ID) return Unsigned_64 is
      Pages : Unsigned_64;
      Saved : constant Unsigned_64 := Mask_IRQs;
   begin
      if not Initialized then
         Restore_IRQs (Saved);
         return 0;
      end if;

      Pages := (if Which = Low_Heap then Low_Heap_State.Pages else High_Heap_State.Pages);
      Restore_IRQs (Saved);
      return (Pages - 1) * Page_Size;
   end Meta_Bytes;

   function Entry_Count (Which : Heap_ID) return Unsigned_64 is
      Total : Unsigned_64;
      Saved : constant Unsigned_64 := Mask_IRQs;
   begin
      if not Initialized then
         Restore_IRQs (Saved);
         return 0;
      end if;

      Total := (if Which = Low_Heap then Low_Heap_State.Total else High_Heap_State.Total);
      Restore_IRQs (Saved);
      return Total;
   end Entry_Count;
end Heap;
