with Interfaces;
with System;
with System.Storage_Elements;
with SWKT_Atomics;
with Heap;

package body Idle_Map is
   use Interfaces;
   use System.Storage_Elements;

   Total_CPUs : Positive    := 1;
   Word_Count : Natural     := 0;
   Base_Addr  : Unsigned_64 := 0;

   function Align4K (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + 16#FFF#) and not 16#FFF#;
   end Align4K;

   function Word_Addr (W : Natural) return System.Address is
   begin
      return To_Address (Integer_Address (Base_Addr + Unsigned_64 (W) * 8));
   end Word_Addr;

   function Valid_Mask (W : Natural) return Unsigned_64 is
      Start_CPU : constant Natural := W * 64;
      Remaining : Natural;
   begin
      if Start_CPU >= Total_CPUs then
         return 0;
      end if;
      Remaining := Total_CPUs - Start_CPU;
      if Remaining >= 64 then
         return Unsigned_64'Last;
      end if;
      return Shift_Left (1, Remaining) - 1;
   end Valid_Mask;

   procedure Init (Count : Positive) is
      Raw : System.Address;
   begin
      Total_CPUs := Count;
      if Count <= 1 then
         Word_Count := 0;
         Base_Addr  := 0;
         return;
      end if;

      Word_Count := (Count + 63) / 64;
      Raw := Heap.Alloc (Heap.Low_Heap, Align4K (Unsigned_64 (Word_Count) * 8));
      if To_Integer (Raw) = 0 then
         Word_Count := 0;
         Base_Addr  := 0;
         return;
      end if;

      Base_Addr := Unsigned_64 (To_Integer (Raw));
      for W in 0 .. Word_Count - 1 loop
         declare
            Slot : Unsigned_64
              with Import, Address => Word_Addr (W);
         begin
            Slot := 0;
         end;
      end loop;
   end Init;

   procedure Set_Idle (ID : CPU_ID) is
      Unused : Unsigned_64;
      pragma Unreferenced (Unused);
   begin
      if Word_Count = 0 or else ID >= Total_CPUs then
         return;
      end if;
      Unused :=
        SWKT_Atomics.Fetch_Or_U64
          (Word_Addr (ID / 64), Shift_Left (1, ID mod 64));
   end Set_Idle;

   procedure Clear_Idle (ID : CPU_ID) is
      Unused : Unsigned_64;
      pragma Unreferenced (Unused);
   begin
      if Word_Count = 0 or else ID >= Total_CPUs then
         return;
      end if;
      Unused :=
        SWKT_Atomics.Fetch_And_U64
          (Word_Addr (ID / 64), not Shift_Left (1, ID mod 64));
   end Clear_Idle;

   function Try_Claim_Idle
     (Exclude : CPU_ID;
      Target  : out CPU_ID) return Boolean
   is
      Addr       : System.Address;
      Raw        : Unsigned_64;
      Candidates : Unsigned_64;
      Bit        : Natural;
      Mask       : Unsigned_64;
      Excl_Word  : constant Natural := Exclude / 64;
      Excl_Bit   : constant Unsigned_64 := Shift_Left (1, Exclude mod 64);
   begin
      Target := Exclude;
      if Word_Count = 0 then
         return False;
      end if;

      for W in 0 .. Word_Count - 1 loop
         Addr := Word_Addr (W);
         loop
            Raw        := SWKT_Atomics.Load_Acquire_U64 (Addr);
            Candidates := Raw and Valid_Mask (W);
            if W = Excl_Word then
               Candidates := Candidates and not Excl_Bit;
            end if;
            exit when Candidates = 0;

            Bit  := SWKT_Atomics.CTZ_U64 (Candidates);
            Mask := Shift_Left (1, Bit);
            if SWKT_Atomics.CAS_U64 (Addr, Raw, Raw and not Mask) then
               Target := W * 64 + Bit;
               return True;
            end if;
         end loop;
      end loop;

      return False;
   end Try_Claim_Idle;
end Idle_Map;
