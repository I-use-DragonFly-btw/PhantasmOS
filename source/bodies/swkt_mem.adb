with System;
with System.Storage_Elements;
with Heap;

package body SWKT_Mem is
   use System.Storage_Elements;
   use type System.Address;

   Page_Size : constant Unsigned_64 := 16#1000#;

   TCB_Stride : constant Unsigned_64 :=
     ((Unsigned_64 (TCB'Size) + 7) / 8 + 63) and not 63;

   procedure Zero_Page (Base : Unsigned_64) is
      type U64_Page is array (0 .. 511) of Unsigned_64;
      P : U64_Page
        with Import, Address => To_Address (Integer_Address (Base));
   begin
      for I in P'Range loop
         P (I) := 0;
      end loop;
   end Zero_Page;

   function Alloc_TCB
     (Home      : CPU_ID;
      Free_List : in out Task_Handle) return Task_Handle
   is
      Raw    : System.Address;
      Base   : Unsigned_64;
      Count  : Unsigned_64;
      Addr   : Unsigned_64;
      Handle : Task_Handle;
   begin
      if Free_List = Null_Task then
         Raw  := Heap.Alloc (Heap.Low_Heap, Page_Size);
         Base := Unsigned_64 (To_Integer (Raw));
         if Base = 0 then
            return Null_Task;
         end if;

         Zero_Page (Base);
         Count := Page_Size / TCB_Stride;
         for I in 0 .. Count - 1 loop
            Addr := Base + I * TCB_Stride;
            declare
               T : TCB
                 with Import, Address => To_Address (Integer_Address (Addr));
            begin
               T.Home_CPU := Unsigned_32 (Home);
               T.State    := State_Unused;
               T.Next     := Free_List;
            end;
            Free_List := To_Address (Integer_Address (Addr));
         end loop;
      end if;

      Handle := Free_List;
      declare
         T : TCB
           with Import, Address => Handle;
      begin
         Free_List := T.Next;
         T :=
           (Home_CPU => Unsigned_32 (Home),
            others   => <>);
      end;
      return Handle;
   end Alloc_TCB;

   procedure Free_TCB
     (Free_List : in out Task_Handle;
      Handle    : Task_Handle)
   is
      T : TCB
        with Import, Address => Handle;
      Home : constant Unsigned_32 := T.Home_CPU;
   begin
      T :=
        (Home_CPU => Home,
         State    => State_Unused,
         Next     => Free_List,
         others   => <>);
      Free_List := Handle;
   end Free_TCB;

   function Alloc_FP_State (Free_List : in out Unsigned_64) return Unsigned_64 is
      Raw   : System.Address;
      Base  : Unsigned_64;
      Count : Unsigned_64;
      Addr  : Unsigned_64;
      Slot  : Unsigned_64;
   begin
      if Free_List = 0 then
         Raw  := Heap.Alloc (Heap.Low_Heap, Page_Size);
         Base := Unsigned_64 (To_Integer (Raw));
         if Base = 0 then
            return 0;
         end if;

         Zero_Page (Base);
         Count := Page_Size / FP_Slot_Bytes;
         for I in 0 .. Count - 1 loop
            Addr := Base + I * FP_Slot_Bytes;
            declare
               Next_Ptr : Unsigned_64
                 with Import, Address => To_Address (Integer_Address (Addr));
            begin
               Next_Ptr := Free_List;
            end;
            Free_List := Addr;
         end loop;
      end if;

      Slot := Free_List;
      declare
         Next_Ptr : Unsigned_64
           with Import, Address => To_Address (Integer_Address (Slot));
      begin
         Free_List := Next_Ptr;
      end;

      declare
         type FP_Words is array (0 .. (FP_Slot_Bytes / 8) - 1) of Unsigned_64;
         W : FP_Words
           with Import, Address => To_Address (Integer_Address (Slot));
      begin
         for I in W'Range loop
            W (I) := 0;
         end loop;
      end;
      return Slot;
   end Alloc_FP_State;

   procedure Free_FP_State (Free_List : in out Unsigned_64; Buf : Unsigned_64) is
   begin
      if Buf = 0 then
         return;
      end if;

      declare
         Next_Ptr : Unsigned_64
           with Import, Address => To_Address (Integer_Address (Buf));
      begin
         Next_Ptr := Free_List;
      end;
      Free_List := Buf;
   end Free_FP_State;

   function Default_Stack_For (Tier : Weight_Tier) return Unsigned_64 is
   begin
      case Tier is
         when Tier_Feather => return 0;
         when Tier_Light   => return Light_Stack_Size;
         when Tier_Elastic => return Elastic_Stack_Size;
         when Tier_Heavy   => return Heavy_Stack_Size;
      end case;
   end Default_Stack_For;

   function Alloc_Stack (Size : Unsigned_64) return Unsigned_64 is
      Raw : constant System.Address := Heap.Alloc (Heap.High_Heap, Size);
   begin
      return Unsigned_64 (To_Integer (Raw));
   end Alloc_Stack;

   procedure Free_Stack (Base : Unsigned_64; Size : Unsigned_64) is
      pragma Unreferenced (Size);
   begin
      if Base = 0 then
         return;
      end if;
      --  Match your Heap.Free signature in source/specs/heap.ads before MP enable.
      Heap.Free (To_Address (Integer_Address (Base)));
   end Free_Stack;
end SWKT_Mem;
