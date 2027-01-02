with System.Storage_Elements;
with Heap;
with MPSC_Inbox;
with Per_CPU;
with SWKT_Atomics;

package body Heap_Arenas is
   use System.Storage_Elements;
   use type System.Address;

   Page_Size : constant Unsigned_64 := 16#1000#;

   type Arena_Record is record
      Base      : Unsigned_64 := 0;
      Limit     : Unsigned_64 := 0;
      Cursor    : Unsigned_64 := 0;
      Free_Head : Unsigned_64 := 0; -- intrusive singly-linked list of 4 KB+ pages
   end record
     with Alignment => 64;

   Arena_Stride : constant Unsigned_64 :=
     ((Unsigned_64 (Arena_Record'Size) + 7) / 8 + 63) and not 63;

   Total_CPUs : Positive    := 1;
   Pool_Base  : Unsigned_64 := 0;

   function Align4K (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + 16#FFF#) and not 16#FFF#;
   end Align4K;

   function Slot_Addr (ID : CPU_ID) return System.Address is
   begin
      return To_Address (Integer_Address (Pool_Base + Unsigned_64 (ID) * Arena_Stride));
   end Slot_Addr;

   function Init (Count : Positive; Bytes_Per_CPU : Unsigned_64 := 16#0020_0000#) return Boolean is
      Meta_Raw  : System.Address;
      Arena_Raw : System.Address;
      Arena_Sz  : constant Unsigned_64 := Align4K (Bytes_Per_CPU);
   begin
      Total_CPUs := Count;
      if Count <= 1 then
         Pool_Base := 0;
         return True;
      end if;

      Meta_Raw := Heap.Alloc (Heap.Low_Heap, Align4K (Unsigned_64 (Count) * Arena_Stride));
      if Meta_Raw = System.Null_Address then
         return False;
      end if;

      Pool_Base := Unsigned_64 (To_Integer (Meta_Raw));

      --  Core 0 stays on the existing Heap
      declare
         A0 : Arena_Record
           with Import, Address => Slot_Addr (0);
      begin
         A0 := (others => <>);
      end;

      for ID in 1 .. Count - 1 loop
         Arena_Raw := Heap.Alloc (Heap.High_Heap, Arena_Sz);
         if Arena_Raw = System.Null_Address then
            return False;
         end if;

         declare
            A    : Arena_Record
              with Import, Address => Slot_Addr (ID);
            Base : constant Unsigned_64 := Unsigned_64 (To_Integer (Arena_Raw));
         begin
            A :=
              (Base      => Base,
               Limit     => Base + Arena_Sz,
               Cursor    => Base,
               Free_Head => 0);
         end;
      end loop;

      return True;
   end Init;

   function Alloc (Size : Unsigned_64) return System.Address is
      ID     : constant CPU_ID      := Per_CPU.My_CPU_ID;
      Actual : constant Unsigned_64 := Align4K (Size);
   begin
      if ID = 0 or else Pool_Base = 0 then
         return Heap.Alloc (Heap.High_Heap, Actual);
      end if;

      declare
         A : Arena_Record
           with Import, Address => Slot_Addr (ID);
         Ret : Unsigned_64;
      begin
         if Actual = Page_Size and then A.Free_Head /= 0 then
            Ret := A.Free_Head;
            declare
               Next_Ptr : Unsigned_64
                 with Import, Address => To_Address (Integer_Address (Ret));
            begin
               A.Free_Head := Next_Ptr;
            end;
            return To_Address (Integer_Address (Ret));
         end if;

         if A.Cursor + Actual > A.Limit then
            return System.Null_Address;
         end if;

         Ret      := A.Cursor;
         A.Cursor := A.Cursor + Actual;
         return To_Address (Integer_Address (Ret));
      end;
   end Alloc;

   procedure Free (Addr : System.Address) is
      ID    : constant CPU_ID      := Per_CPU.My_CPU_ID;
      P     : constant Unsigned_64 := Unsigned_64 (To_Integer (Addr));
      Owner : CPU_ID;
   begin
      if Addr = System.Null_Address then
         return;
      end if;

      Owner := Owner_Of (Addr);

      --  Fast path: calling core owns this block
      if Owner = ID then
         if ID = 0 or else Pool_Base = 0 then
            Heap.Free (Addr);
         else
            declare
               A : Arena_Record
                 with Import, Address => Slot_Addr (ID);
               Next_Ptr : Unsigned_64
                 with Import, Address => To_Address (Integer_Address (P));
            begin
               Next_Ptr    := A.Free_Head;
               A.Free_Head := P;
            end;
         end if;
         return;
      end if;

      --  Slow path: ship back to owner core's inbox + ring SGI 0
      if Owner < Total_CPUs then
         declare
            Msg : IPI_Message;
         begin
            --  Set Msg fields to match your IPI_Message record in swkt_types.ads
            --  (e.g., kind/op => IPI_Free, addr/arg => P)
            SWKT_Atomics.DSB_ISH;
            if MPSC_Inbox.Push (Owner, Msg) then
               Per_CPU.Send_IPI (Owner);
            end if;
         end;
      end if;
   end Free;

   function Owner_Of (Addr : System.Address) return CPU_ID is
      P : constant Unsigned_64 := Unsigned_64 (To_Integer (Addr));
   begin
      if Pool_Base = 0 then
         return 0;
      end if;

      for ID in 1 .. Total_CPUs - 1 loop
         declare
            A : Arena_Record
              with Import, Address => Slot_Addr (ID);
         begin
            if P >= A.Base and then P < A.Limit then
               return ID;
            end if;
         end;
      end loop;

      return 0;
   end Owner_Of;
end Heap_Arenas;
