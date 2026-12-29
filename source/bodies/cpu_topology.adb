with System.Machine_Code;
with System.Storage_Elements;
with Heap;

package body CPU_Topology is
   use System.Machine_Code;
   use System.Storage_Elements;

   FDT_Magic      : constant Unsigned_32 := 16#D00D_FEED#;
   FDT_Begin_Node : constant Unsigned_32 := 1;
   FDT_End_Node   : constant Unsigned_32 := 2;
   FDT_Prop       : constant Unsigned_32 := 3;
   FDT_Nop        : constant Unsigned_32 := 4;
   FDT_End        : constant Unsigned_32 := 9;

   MPIDR_Aff_Mask : constant Unsigned_64 := 16#0000_00FF_00FF_FFFF#;

   Initialized    : Boolean     := False;
   Total_CPUs     : Positive    := 1;
   Aff_Table_Addr : Unsigned_64 := 0;
   Boot_Aff_Cache : Unsigned_64 := 0;

   function Read_Byte (Addr : Unsigned_64) return Unsigned_8 is
      B : Unsigned_8
        with Import, Address => To_Address (Integer_Address (Addr));
   begin
      return B;
   end Read_Byte;

   function Read_BE32 (Addr : Unsigned_64) return Unsigned_32 is
      type Bytes_4 is array (0 .. 3) of Unsigned_8;
      B : Bytes_4
        with Import, Address => To_Address (Integer_Address (Addr));
   begin
      return Shift_Left (Unsigned_32 (B (0)), 24)
        or Shift_Left (Unsigned_32 (B (1)), 16)
        or Shift_Left (Unsigned_32 (B (2)), 8)
        or Unsigned_32 (B (3));
   end Read_BE32;

   function Align4 (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + 3) and not 3;
   end Align4;

   function Align4K (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + 16#FFF#) and not 16#FFF#;
   end Align4K;

   function C_Str_Equals
     (Base    : Unsigned_64;
      Offset  : Unsigned_64;
      Limit   : Unsigned_64;
      Literal : String) return Boolean
   is
      Len : constant Unsigned_64 := Unsigned_64 (Literal'Length);
   begin
      if Offset >= Limit or else Len >= Limit - Offset then
         return False;
      end if;

      for I in 0 .. Literal'Length - 1 loop
         if Read_Byte (Base + Offset + Unsigned_64 (I))
           /= Unsigned_8 (Character'Pos (Literal (Literal'First + I)))
         then
            return False;
         end if;
      end loop;

      return Read_Byte (Base + Offset + Len) = 0;
   end C_Str_Equals;

   function Prop_Is_CPU (Addr : Unsigned_64; Len : Unsigned_64) return Boolean is
   begin
      if Len < 3 then
         return False;
      end if;

      if Read_Byte (Addr) /= Unsigned_8 (Character'Pos ('c'))
        or else Read_Byte (Addr + 1) /= Unsigned_8 (Character'Pos ('p'))
        or else Read_Byte (Addr + 2) /= Unsigned_8 (Character'Pos ('u'))
      then
         return False;
      end if;

      return Len = 3 or else Read_Byte (Addr + 3) = 0;
   end Prop_Is_CPU;

   function Prop_Is_Disabled (Addr : Unsigned_64; Len : Unsigned_64) return Boolean is
      Lit : constant String := "disabled";
   begin
      if Len < Unsigned_64 (Lit'Length) then
         return False;
      end if;

      for I in 0 .. Lit'Length - 1 loop
         if Read_Byte (Addr + Unsigned_64 (I))
           /= Unsigned_8 (Character'Pos (Lit (Lit'First + I)))
         then
            return False;
         end if;
      end loop;
      return True;
   end Prop_Is_Disabled;

   function Read_My_Affinity return Unsigned_64 is
      Val : Unsigned_64;
   begin
      Asm (Template => "mrs %0, mpidr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", Val),
           Volatile => True);
      return Val and MPIDR_Aff_Mask;
   end Read_My_Affinity;

   procedure Store_Affinity (Index : Natural; Val : Unsigned_64) is
      Slot : Unsigned_64
        with Import,
             Address =>
               To_Address (Integer_Address (Aff_Table_Addr + Unsigned_64 (Index) * 8));
   begin
      Slot := Val;
   end Store_Affinity;

   function Load_Affinity (Index : Natural) return Unsigned_64 is
      Slot : Unsigned_64
        with Import,
             Address =>
               To_Address (Integer_Address (Aff_Table_Addr + Unsigned_64 (Index) * 8));
   begin
      return Slot;
   end Load_Affinity;

   procedure Scan_DTB
     (Struct_Base : Unsigned_64;
      Struct_Size : Unsigned_64;
      Str_Base    : Unsigned_64;
      Str_Size    : Unsigned_64;
      Store_Mode  : Boolean;
      Capacity    : Natural;
      Found       : out Natural)
   is
      Offset      : Unsigned_64 := 0;
      Tok         : Unsigned_32;
      Depth       : Natural     := 0;
      In_CPUs     : Boolean     := False;
      In_CPU_Node : Boolean     := False;
      Is_CPU      : Boolean     := False;
      Has_Reg     : Boolean     := False;
      Disabled    : Boolean     := False;
      Addr_Cells  : Natural     := 2;
      Reg_Val     : Unsigned_64 := 0;
      Name_Start  : Unsigned_64;
      Name_End    : Unsigned_64;
      Name_Len    : Unsigned_64;
      Prop_Len    : Unsigned_64;
      Name_Off    : Unsigned_64;
      Val_Off     : Unsigned_64;
      Padded_Len  : Unsigned_64;
   begin
      Found := 0;

      while Offset <= Struct_Size and then Struct_Size - Offset >= 4 loop
         Tok    := Read_BE32 (Struct_Base + Offset);
         Offset := Offset + 4;

         case Tok is
            when FDT_Begin_Node =>
               Name_Start := Offset;
               Name_End   := Offset;
               while Name_End < Struct_Size
                 and then Read_Byte (Struct_Base + Name_End) /= 0
               loop
                  Name_End := Name_End + 1;
               end loop;

               if Name_End >= Struct_Size then
                  return;
               end if;

               Name_Len := Name_End - Name_Start;
               Offset   := Align4 (Name_End + 1);

               if Depth = 1
                 and then Name_Len = 4
                 and then C_Str_Equals (Struct_Base, Name_Start, Struct_Size, "cpus")
               then
                  In_CPUs    := True;
                  Addr_Cells := 2;
               elsif Depth = 2 and then In_CPUs then
                  In_CPU_Node := True;
                  Is_CPU      := False;
                  Has_Reg     := False;
                  Disabled    := False;
                  Reg_Val     := 0;
               end if;

               Depth := Depth + 1;

            when FDT_End_Node =>
               if Depth = 0 then
                  return;
               end if;
               Depth := Depth - 1;

               if Depth = 2 and then In_CPU_Node then
                  if Is_CPU and then Has_Reg and then not Disabled then
                     if Store_Mode and then Found < Capacity then
                        Store_Affinity (Found, Reg_Val and MPIDR_Aff_Mask);
                     end if;
                     Found := Found + 1;
                  end if;
                  In_CPU_Node := False;
               elsif Depth = 1 and then In_CPUs then
                  In_CPUs := False;
               end if;

            when FDT_Prop =>
               if Struct_Size - Offset < 8 then
                  return;
               end if;
               Prop_Len := Unsigned_64 (Read_BE32 (Struct_Base + Offset));
               Name_Off := Unsigned_64 (Read_BE32 (Struct_Base + Offset + 4));
               Val_Off  := Offset + 8;

               if Prop_Len > Struct_Size - Val_Off then
                  return;
               end if;

               if Depth = 2 and then In_CPUs then
                  if C_Str_Equals (Str_Base, Name_Off, Str_Size, "#address-cells")
                    and then Prop_Len = 4
                  then
                     Addr_Cells := Natural (Read_BE32 (Struct_Base + Val_Off));
                  end if;
               elsif Depth = 3 and then In_CPU_Node then
                  if C_Str_Equals (Str_Base, Name_Off, Str_Size, "device_type") then
                     if Prop_Is_CPU (Struct_Base + Val_Off, Prop_Len) then
                        Is_CPU := True;
                     end if;
                  elsif C_Str_Equals (Str_Base, Name_Off, Str_Size, "status") then
                     if Prop_Is_Disabled (Struct_Base + Val_Off, Prop_Len) then
                        Disabled := True;
                     end if;
                  elsif C_Str_Equals (Str_Base, Name_Off, Str_Size, "reg") then
                     if Addr_Cells = 1 and then Prop_Len >= 4 then
                        Reg_Val := Unsigned_64 (Read_BE32 (Struct_Base + Val_Off));
                        Has_Reg := True;
                     elsif Addr_Cells = 2 and then Prop_Len >= 8 then
                        Reg_Val :=
                          Shift_Left (Unsigned_64 (Read_BE32 (Struct_Base + Val_Off)), 32)
                          or Unsigned_64 (Read_BE32 (Struct_Base + Val_Off + 4));
                        Has_Reg := True;
                     end if;
                  end if;
               end if;

               Padded_Len := Align4 (Prop_Len);
               if Padded_Len > Struct_Size - Val_Off then
                  return;
               end if;
               Offset := Val_Off + Padded_Len;

            when FDT_Nop =>
               null;

            when FDT_End =>
               return;

            when others =>
               return;
         end case;
      end loop;
   end Scan_DTB;

   procedure Init_From_DTB
     (DTB_Addr : System.Address;
      DTB_Size : Unsigned_64)
   is
      Base        : constant Unsigned_64 := Unsigned_64 (To_Integer (DTB_Addr));
      Total_Size  : Unsigned_64;
      Off_Struct  : Unsigned_64;
      Off_Strings : Unsigned_64;
      Size_Str    : Unsigned_64;
      Size_Struct : Unsigned_64;
      Count       : Natural := 0;
      Stored      : Natural := 0;
      Raw         : System.Address;
      Tmp         : Unsigned_64;
   begin
      Boot_Aff_Cache := Read_My_Affinity;
      Total_CPUs     := 1;
      Aff_Table_Addr := 0;
      Initialized    := True;

      if Base = 0 or else DTB_Size < 40 then
         return;
      end if;

      if Read_BE32 (Base) /= FDT_Magic then
         return;
      end if;

      Total_Size  := Unsigned_64 (Read_BE32 (Base + 4));
      Off_Struct  := Unsigned_64 (Read_BE32 (Base + 8));
      Off_Strings := Unsigned_64 (Read_BE32 (Base + 12));
      Size_Str    := Unsigned_64 (Read_BE32 (Base + 32));
      Size_Struct := Unsigned_64 (Read_BE32 (Base + 36));

      if Total_Size < 40
        or else Total_Size > DTB_Size
        or else Off_Struct > Total_Size
        or else Size_Struct > Total_Size - Off_Struct
        or else Off_Strings > Total_Size
        or else Size_Str > Total_Size - Off_Strings
      then
         return;
      end if;

      Scan_DTB
        (Base + Off_Struct, Size_Struct,
         Base + Off_Strings, Size_Str,
         Store_Mode => False, Capacity => 0, Found => Count);

      if Count <= 1 then
         return;
      end if;

      Raw := Heap.Alloc (Heap.Low_Heap, Align4K (Unsigned_64 (Count) * 8));
      if To_Integer (Raw) = 0 then
         return;
      end if;

      Aff_Table_Addr := Unsigned_64 (To_Integer (Raw));
      Scan_DTB
        (Base + Off_Struct, Size_Struct,
         Base + Off_Strings, Size_Str,
         Store_Mode => True, Capacity => Count, Found => Stored);

      if Stored = 0 then
         Aff_Table_Addr := 0;
         return;
      end if;

      Total_CPUs := (if Stored < Count then Stored else Count);

      --  Ensure boot core's MPIDR affinity sits at logical CPU_ID 0
      for I in 0 .. Total_CPUs - 1 loop
         if Load_Affinity (I) = Boot_Aff_Cache then
            if I /= 0 then
               Tmp := Load_Affinity (0);
               Store_Affinity (0, Boot_Aff_Cache);
               Store_Affinity (I, Tmp);
            end if;
            return;
         end if;
      end loop;

      --  Boot affinity absent from DTB: pin boot core safely as single CPU
      Store_Affinity (0, Boot_Aff_Cache);
      Total_CPUs := 1;
   end Init_From_DTB;

   function Is_Initialized return Boolean is
   begin
      return Initialized;
   end Is_Initialized;

   function CPU_Count return Positive is
   begin
      return Total_CPUs;
   end CPU_Count;

   function Affinity_Of (ID : CPU_ID) return Unsigned_64 is
   begin
      if Aff_Table_Addr = 0 or else ID >= Total_CPUs then
         return Boot_Aff_Cache;
      end if;
      return Load_Affinity (ID);
   end Affinity_Of;

   function Lookup_CPU_ID (Affinity : Unsigned_64) return CPU_ID is
      Masked : constant Unsigned_64 := Affinity and MPIDR_Aff_Mask;
   begin
      if Aff_Table_Addr = 0 then
         return 0;
      end if;

      for I in 0 .. Total_CPUs - 1 loop
         if Load_Affinity (I) = Masked then
            return I;
         end if;
      end loop;
      return 0;
   end Lookup_CPU_ID;
end CPU_Topology;
