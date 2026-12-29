with Interfaces;
with System;
with System.Machine_Code;
with System.Storage_Elements;
with Heap;

package body MMU is
   use Interfaces;
   use System.Machine_Code;
   use System.Storage_Elements;

   --  Address space geometry: T0SZ = 30 => 34-bit VA (16 GiB), 4 KB granule
   T0SZ_Value : constant Unsigned_64 := 30;
   VA_Limit   : constant Unsigned_64 := Shift_Left (1, 34); -- 0x4_0000_0000
   Size_1G    : constant Unsigned_64 := Shift_Left (1, 30); -- 0x0_4000_0000
   Size_2M    : constant Unsigned_64 := Shift_Left (1, 21); -- 0x0_0020_0000
   Size_4K    : constant Unsigned_64 := Shift_Left (1, 12); -- 0x0_0000_1000

   --  Descriptor masks & bits (VMSAv8-64, 4 KB granule, EL1&0 stage 1)
   Desc_Block : constant Unsigned_64 := 2#01#;
   Desc_Table : constant Unsigned_64 := 2#11#;
   Desc_Page  : constant Unsigned_64 := 2#11#;
   Desc_Type  : constant Unsigned_64 := 2#11#;

   OA_Mask_1G : constant Unsigned_64 := 16#0000_FFFF_C000_0000#;
   OA_Mask_2M : constant Unsigned_64 := 16#0000_FFFF_FFE0_0000#;
   OA_Mask_4K : constant Unsigned_64 := 16#0000_FFFF_FFFF_F000#;

   Attr_Device : constant Unsigned_64 := Shift_Left (0, 2); -- MAIR Attr0
   Attr_Normal : constant Unsigned_64 := Shift_Left (1, 2); -- MAIR Attr1

   AP_EL1_RW : constant Unsigned_64 := Shift_Left (0, 6);
   AP_EL1_RO : constant Unsigned_64 := Shift_Left (2, 6);

   SH_Outer : constant Unsigned_64 := Shift_Left (2, 8);
   SH_Inner : constant Unsigned_64 := Shift_Left (3, 8);

   AF_Bit  : constant Unsigned_64 := Shift_Left (1, 10);
   PXN_Bit : constant Unsigned_64 := Shift_Left (1, 53);
   UXN_Bit : constant Unsigned_64 := Shift_Left (1, 54);

   Device_RW_Flags : constant Unsigned_64 :=
     Attr_Device or AP_EL1_RW or SH_Outer or AF_Bit or PXN_Bit or UXN_Bit;

   Normal_RW_NX_Flags : constant Unsigned_64 :=
     Attr_Normal or AP_EL1_RW or SH_Inner or AF_Bit or PXN_Bit or UXN_Bit;

   Normal_RO_NX_Flags : constant Unsigned_64 :=
     Attr_Normal or AP_EL1_RO or SH_Inner or AF_Bit or PXN_Bit or UXN_Bit;

   Normal_RO_X_Flags : constant Unsigned_64 :=
     Attr_Normal or AP_EL1_RO or SH_Inner or AF_Bit or UXN_Bit;

   --  MAIR_EL1: Attr0 = 0x00 (Device-nGnRnE), Attr1 = 0xFF (Normal WB RW-Alloc)
   MAIR_Value : constant Unsigned_64 := 16#0000_0000_0000_FF00#;

   --  SCTLR_EL1 control bits (ARMv8.0-A)
   SCTLR_M   : constant Unsigned_64 := Shift_Left (1, 0);
   SCTLR_C   : constant Unsigned_64 := Shift_Left (1, 2);
   SCTLR_SA  : constant Unsigned_64 := Shift_Left (1, 3);
   SCTLR_I   : constant Unsigned_64 := Shift_Left (1, 12);
   SCTLR_WXN : constant Unsigned_64 := Shift_Left (1, 19);

   --  Table-driven MMIO regions (exact QEMU virt windows; swap for i.MX8MQ later)
   type MMIO_Region is record
      Base : Unsigned_64;
      Size : Unsigned_64;
   end record;

   MMIO_Regions : constant array (Positive range <>) of MMIO_Region :=
     (1 => (Base => 16#0800_0000#, Size => 16#0001_0000#), -- GICv2 GICD (64 KB)
      2 => (Base => 16#0801_0000#, Size => 16#0001_0000#), -- GICv2 GICC (64 KB)
      3 => (Base => 16#0900_0000#, Size => 16#0000_1000#)); -- PL011 UART0 (4 KB)

   --  Linker boundary symbols
   Kernel_Start_Sym : Character
     with Import, Convention => C, External_Name => "__kernel_start";
   Text_Start_Sym : Character
     with Import, Convention => C, External_Name => "__text_start";
   Text_End_Sym : Character
     with Import, Convention => C, External_Name => "__text_end";
   Rodata_Start_Sym : Character
     with Import, Convention => C, External_Name => "__rodata_start";
   Rodata_End_Sym : Character
     with Import, Convention => C, External_Name => "__rodata_end";
   Symtab_Start_Sym : Character
     with Import, Convention => C, External_Name => "__symtab_start";
   Symtab_End_Sym : Character
     with Import, Convention => C, External_Name => "__symtab_end";
   Data_Start_Sym : Character
     with Import, Convention => C, External_Name => "__data_start";
   Data_End_Sym : Character
     with Import, Convention => C, External_Name => "__data_end";
   BSS_Start_Sym : Character
     with Import, Convention => C, External_Name => "__bss_start";
   BSS_End_Sym : Character
     with Import, Convention => C, External_Name => "__bss_end";
   Stack_Bottom_Sym : Character
     with Import, Convention => C, External_Name => "__stack_bottom";
   Stack_Top_Sym : Character
     with Import, Convention => C, External_Name => "__stack_top";
   Kernel_End_Sym : Character
     with Import, Convention => C, External_Name => "__kernel_end";

   type Kernel_Layout is record
      Kernel_Start : Unsigned_64;
      Text_Start   : Unsigned_64;
      Text_End     : Unsigned_64;
      Rodata_Start : Unsigned_64;
      Rodata_End   : Unsigned_64;
      Symtab_Start : Unsigned_64;
      Symtab_End   : Unsigned_64;
      Data_Start   : Unsigned_64;
      Data_End     : Unsigned_64;
      BSS_Start    : Unsigned_64;
      BSS_End      : Unsigned_64;
      Stack_Bottom : Unsigned_64;
      Stack_Top    : Unsigned_64;
      Kernel_End   : Unsigned_64;
   end record;

   --  Level 1 table: 16 entries (128 bytes, 128-byte aligned for T0SZ = 30)
   subtype L1_Index_Range is Natural range 0 .. 15;
   type L1_Table_Type is array (L1_Index_Range) of Unsigned_64
     with Alignment => 128,
          Size      => 16 * 64;

   subtype Entry_Index is Natural range 0 .. 511;
   type Table_Page is array (Entry_Index) of Unsigned_64;

   L1_Table        : L1_Table_Type;
   Allocated_Count : Unsigned_64 := 0;

   function Sym_Addr (Addr : System.Address) return Unsigned_64 is
   begin
      return Unsigned_64 (To_Integer (Addr));
   end Sym_Addr;

   function Is_Aligned (Addr, Align : Unsigned_64) return Boolean is
   begin
      return (Addr and (Align - 1)) = 0;
   end Is_Aligned;

   function In_Range (Addr, First, Last : Unsigned_64) return Boolean is
   begin
      return Addr >= First and then Addr < Last;
   end In_Range;

   function L1_Index (Addr : Unsigned_64) return L1_Index_Range is
   begin
      return L1_Index_Range (Shift_Right (Addr, 30) and 16#F#);
   end L1_Index;

   function L2_Index (Addr : Unsigned_64) return Entry_Index is
   begin
      return Entry_Index (Shift_Right (Addr, 21) and 16#1FF#);
   end L2_Index;

   function L3_Index (Addr : Unsigned_64) return Entry_Index is
   begin
      return Entry_Index (Shift_Right (Addr, 12) and 16#1FF#);
   end L3_Index;

   function Read_Layout return Kernel_Layout is
   begin
      return
        (Kernel_Start => Sym_Addr (Kernel_Start_Sym'Address),
         Text_Start   => Sym_Addr (Text_Start_Sym'Address),
         Text_End     => Sym_Addr (Text_End_Sym'Address),
         Rodata_Start => Sym_Addr (Rodata_Start_Sym'Address),
         Rodata_End   => Sym_Addr (Rodata_End_Sym'Address),
         Symtab_Start => Sym_Addr (Symtab_Start_Sym'Address),
         Symtab_End   => Sym_Addr (Symtab_End_Sym'Address),
         Data_Start   => Sym_Addr (Data_Start_Sym'Address),
         Data_End     => Sym_Addr (Data_End_Sym'Address),
         BSS_Start    => Sym_Addr (BSS_Start_Sym'Address),
         BSS_End      => Sym_Addr (BSS_End_Sym'Address),
         Stack_Bottom => Sym_Addr (Stack_Bottom_Sym'Address),
         Stack_Top    => Sym_Addr (Stack_Top_Sym'Address),
         Kernel_End   => Sym_Addr (Kernel_End_Sym'Address));
   end Read_Layout;

   function Is_Valid_Layout (L : Kernel_Layout) return Boolean is
   begin
      return Is_Aligned (L.Kernel_Start, Size_4K)
        and then Is_Aligned (L.Text_Start, Size_4K)
        and then Is_Aligned (L.Text_End, Size_4K)
        and then Is_Aligned (L.Rodata_Start, Size_4K)
        and then Is_Aligned (L.Rodata_End, Size_4K)
        and then Is_Aligned (L.Symtab_Start, Size_4K)
        and then Is_Aligned (L.Symtab_End, Size_4K)
        and then Is_Aligned (L.Data_Start, Size_4K)
        and then Is_Aligned (L.Data_End, Size_4K)
        and then Is_Aligned (L.BSS_Start, Size_4K)
        and then Is_Aligned (L.BSS_End, Size_4K)
        and then Is_Aligned (L.Stack_Bottom, Size_4K)
        and then Is_Aligned (L.Stack_Top, Size_4K)
        and then Is_Aligned (L.Kernel_End, Size_4K)
        and then L.Kernel_Start < L.Text_Start
        and then L.Text_Start   < L.Text_End
        and then L.Text_End     < L.Rodata_Start
        and then L.Rodata_Start <= L.Rodata_End
        and then L.Rodata_End   < L.Symtab_Start
        and then L.Symtab_Start <= L.Symtab_End
        and then L.Symtab_End   < L.Data_Start
        and then L.Data_Start   <= L.Data_End
        and then L.Data_End     < L.BSS_Start
        and then L.BSS_Start    <= L.BSS_End
        and then L.BSS_End      < L.Stack_Bottom
        and then L.Stack_Bottom < L.Stack_Top
        and then L.Stack_Top    < L.Kernel_End
        and then L.Kernel_End   <= VA_Limit;
   end Is_Valid_Layout;

   procedure Zero_Table (Table_Addr : Unsigned_64) is
      Table : Table_Page
        with Import, Address => To_Address (Integer_Address (Table_Addr));
   begin
      for I in Entry_Index loop
         Table (I) := 0;
      end loop;
   end Zero_Table;

   function Alloc_Table (Ok : out Boolean) return Unsigned_64 is
      Raw  : constant System.Address := Heap.Alloc (Heap.Low_Heap, Size_4K);
      Addr : constant Unsigned_64    := Sym_Addr (Raw);
   begin
      if Addr = 0 or else not Is_Aligned (Addr, Size_4K) then
         Ok := False;
         return 0;
      end if;

      Zero_Table (Addr);
      Allocated_Count := Allocated_Count + 1;
      Ok := True;
      return Addr;
   end Alloc_Table;

   function Get_Or_Create_L2
     (L1_Idx : L1_Index_Range;
      Ok     : out Boolean) return Unsigned_64
   is
      Ent      : constant Unsigned_64 := L1_Table (L1_Idx);
      New_Addr : Unsigned_64;
   begin
      if (Ent and Desc_Type) = Desc_Table then
         Ok := True;
         return Ent and OA_Mask_4K;
      elsif Ent /= 0 then
         Ok := False;
         return 0;
      end if;

      New_Addr := Alloc_Table (Ok);
      if not Ok then
         return 0;
      end if;

      L1_Table (L1_Idx) := (New_Addr and OA_Mask_4K) or Desc_Table;
      return New_Addr;
   end Get_Or_Create_L2;

   function Get_Or_Create_L3
     (L2_Addr : Unsigned_64;
      L2_Idx  : Entry_Index;
      Ok      : out Boolean) return Unsigned_64
   is
      L2 : Table_Page
        with Import, Address => To_Address (Integer_Address (L2_Addr));
      Ent      : constant Unsigned_64 := L2 (L2_Idx);
      New_Addr : Unsigned_64;
   begin
      if (Ent and Desc_Type) = Desc_Table then
         Ok := True;
         return Ent and OA_Mask_4K;
      elsif Ent /= 0 then
         Ok := False;
         return 0;
      end if;

      New_Addr := Alloc_Table (Ok);
      if not Ok then
         return 0;
      end if;

      L2 (L2_Idx) := (New_Addr and OA_Mask_4K) or Desc_Table;
      return New_Addr;
   end Get_Or_Create_L3;

   procedure Map_Block_1G
     (Addr  : Unsigned_64;
      Flags : Unsigned_64)
   is
   begin
      L1_Table (L1_Index (Addr)) := (Addr and OA_Mask_1G) or Flags or Desc_Block;
   end Map_Block_1G;

   procedure Map_Block_2M
     (Addr  : Unsigned_64;
      Flags : Unsigned_64;
      Ok    : out Boolean)
   is
      L2_Addr : constant Unsigned_64 := Get_Or_Create_L2 (L1_Index (Addr), Ok);
   begin
      if not Ok then
         return;
      end if;

      declare
         L2 : Table_Page
           with Import, Address => To_Address (Integer_Address (L2_Addr));
      begin
         L2 (L2_Index (Addr)) := (Addr and OA_Mask_2M) or Flags or Desc_Block;
      end;
   end Map_Block_2M;

   procedure Map_Page_4K
     (Addr  : Unsigned_64;
      Flags : Unsigned_64;
      Ok    : out Boolean)
   is
      L2_Addr : Unsigned_64;
      L3_Addr : Unsigned_64;
   begin
      L2_Addr := Get_Or_Create_L2 (L1_Index (Addr), Ok);
      if not Ok then
         return;
      end if;

      L3_Addr := Get_Or_Create_L3 (L2_Addr, L2_Index (Addr), Ok);
      if not Ok then
         return;
      end if;

      declare
         L3 : Table_Page
           with Import, Address => To_Address (Integer_Address (L3_Addr));
      begin
         L3 (L3_Index (Addr)) := (Addr and OA_Mask_4K) or Flags or Desc_Page;
      end;
   end Map_Page_4K;

   procedure Map_MMIO_Region
     (Base : Unsigned_64;
      Size : Unsigned_64;
      Ok   : out Boolean)
   is
      Addr   : Unsigned_64;
      Finish : Unsigned_64;
   begin
      if Size = 0 or else Base >= VA_Limit then
         Ok := True;
         return;
      end if;

      Addr   := Base and not (Size_4K - 1);
      Finish :=
        (if Size > VA_Limit - Base then VA_Limit else Base + Size);
      Finish := (Finish + Size_4K - 1) and not (Size_4K - 1);
      if Finish > VA_Limit then
         Finish := VA_Limit;
      end if;

      while Addr < Finish loop
         if Is_Aligned (Addr, Size_2M) and then Finish - Addr >= Size_2M then
            Map_Block_2M (Addr, Device_RW_Flags, Ok);
            if not Ok then
               return;
            end if;
            Addr := Addr + Size_2M;
         else
            Map_Page_4K (Addr, Device_RW_Flags, Ok);
            if not Ok then
               return;
            end if;
            Addr := Addr + Size_4K;
         end if;
      end loop;

      Ok := True;
   end Map_MMIO_Region;

   procedure Map_RAM
     (RAM_Start : Unsigned_64;
      RAM_End   : Unsigned_64;
      L         : Kernel_Layout;
      Ok        : out Boolean)
   is
      Addr : Unsigned_64 := L.Text_Start;
   begin
      if L.Kernel_Start < RAM_Start or else L.Kernel_End > RAM_End then
         Ok := False;
         return;
      end if;

      --  Starts at __text_start so low RAM and .text.img_header stay unmapped
      while Addr < RAM_End loop
         if Addr >= L.Kernel_End
           and then Is_Aligned (Addr, Size_1G)
           and then RAM_End - Addr >= Size_1G
         then
            Map_Block_1G (Addr, Normal_RW_NX_Flags);
            Addr := Addr + Size_1G;
         elsif Addr >= L.Kernel_End
           and then Is_Aligned (Addr, Size_2M)
           and then RAM_End - Addr >= Size_2M
         then
            Map_Block_2M (Addr, Normal_RW_NX_Flags, Ok);
            if not Ok then
               return;
            end if;
            Addr := Addr + Size_2M;
         else
            if In_Range (Addr, L.Text_Start, L.Text_End) then
               Map_Page_4K (Addr, Normal_RO_X_Flags, Ok);
            elsif In_Range (Addr, L.Rodata_Start, L.Rodata_End)
              or else In_Range (Addr, L.Symtab_Start, L.Symtab_End)
            then
               Map_Page_4K (Addr, Normal_RO_NX_Flags, Ok);
            elsif In_Range (Addr, L.Data_Start, L.Data_End)
              or else In_Range (Addr, L.BSS_Start, L.BSS_End)
              or else In_Range (Addr, L.Stack_Bottom, L.Stack_Top)
              or else Addr >= L.Kernel_End
            then
               Map_Page_4K (Addr, Normal_RW_NX_Flags, Ok);
            else
               --  Guard page: leave L3 descriptor zero (unmapped)
               Ok := True;
            end if;

            if not Ok then
               return;
            end if;
            Addr := Addr + Size_4K;
         end if;
      end loop;

      Ok := True;
   end Map_RAM;

   function Read_PARange return Unsigned_64 is
      MMFR0 : Unsigned_64;
   begin
      Asm (Template => "mrs %0, id_aa64mmfr0_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", MMFR0),
           Volatile => True);
      return MMFR0 and 16#F#;
   end Read_PARange;

   function Build_TCR return Unsigned_64 is
      PA  : constant Unsigned_64 := Read_PARange;
      IPS : constant Unsigned_64 := (if PA > 5 then 5 else PA);
   begin
      return T0SZ_Value                  -- [5:0]   = 30 (16 GiB VA)
        or Shift_Left (1, 8)             -- [9:8]   = IRGN0 WB RW-Alloc
        or Shift_Left (1, 10)            -- [11:10] = ORGN0 WB RW-Alloc
        or Shift_Left (3, 12)            -- [13:12] = SH0 Inner Shareable
        or Shift_Left (0, 14)            -- [15:14] = TG0 4 KB granule
        or Shift_Left (T0SZ_Value, 16)   -- [21:16] = T1SZ
        or Shift_Left (1, 23)            -- [23]    = EPD1 (disable TTBR1)
        or Shift_Left (2, 30)            -- [31:30] = TG1 4 KB granule
        or Shift_Left (IPS, 32);         -- [34:32] = IPS from PARange
   end Build_TCR;

   procedure Enable_MMU (TTBR0_Val : Unsigned_64) is
      TCR_Val   : constant Unsigned_64 := Build_TCR;
      SCTLR_Val : Unsigned_64;
   begin
      Asm (Template =>
             "dsb sy" & ASCII.LF &
             "msr mair_el1, %0" & ASCII.LF &
             "msr tcr_el1, %1" & ASCII.LF &
             "msr ttbr0_el1, %2" & ASCII.LF &
             "isb" & ASCII.LF &
             "tlbi vmalle1" & ASCII.LF &
             "ic iallu" & ASCII.LF &
             "dsb sy" & ASCII.LF &
             "isb",
           Inputs   =>
             (Unsigned_64'Asm_Input ("r", MAIR_Value),
              Unsigned_64'Asm_Input ("r", TCR_Val),
              Unsigned_64'Asm_Input ("r", TTBR0_Val)),
           Clobber  => "memory",
           Volatile => True);

      Asm (Template => "mrs %0, sctlr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", SCTLR_Val),
           Volatile => True);

      SCTLR_Val :=
        SCTLR_Val or SCTLR_M or SCTLR_C or SCTLR_SA or SCTLR_I or SCTLR_WXN;

      Asm (Template =>
             "msr sctlr_el1, %0" & ASCII.LF &
             "isb",
           Inputs   => Unsigned_64'Asm_Input ("r", SCTLR_Val),
           Clobber  => "memory",
           Volatile => True);
   end Enable_MMU;

   function Init
     (RAM_Base : Unsigned_64;
      RAM_Size : Unsigned_64) return Boolean
   is
      Layout    : constant Kernel_Layout := Read_Layout;
      RAM_Start : Unsigned_64;
      RAM_End   : Unsigned_64;
      Ok        : Boolean := False;
   begin
      if RAM_Size = 0 or else RAM_Base >= VA_Limit then
         return False;
      end if;

      if not Is_Valid_Layout (Layout) then
         return False;
      end if;

      RAM_Start := RAM_Base and not (Size_4K - 1);
      RAM_End   :=
        (if RAM_Size > VA_Limit - RAM_Base then VA_Limit else RAM_Base + RAM_Size);
      RAM_End   := RAM_End and not (Size_4K - 1);

      if RAM_Start >= RAM_End then
         return False;
      end if;

      Allocated_Count := 0;
      for I in L1_Index_Range loop
         L1_Table (I) := 0;
      end loop;

      for R of MMIO_Regions loop
         Map_MMIO_Region (R.Base, R.Size, Ok);
         if not Ok then
            return False;
         end if;
      end loop;

      Map_RAM (RAM_Start, RAM_End, Layout, Ok);
      if not Ok then
         return False;
      end if;

      Enable_MMU (Sym_Addr (L1_Table'Address));
      return True;
   end Init;

   function Is_Enabled return Boolean is
      SCTLR_Val : Unsigned_64;
   begin
      Asm (Template => "mrs %0, sctlr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", SCTLR_Val),
           Volatile => True);
      return (SCTLR_Val and SCTLR_M) /= 0;
   end Is_Enabled;

   function Tables_Allocated return Unsigned_64 is
   begin
      return Allocated_Count;
   end Tables_Allocated;
end MMU;
