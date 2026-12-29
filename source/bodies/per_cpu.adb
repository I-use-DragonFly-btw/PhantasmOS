with System.Machine_Code;
with System.Storage_Elements;
with SWKT_Atomics;
with CPU_Topology;
with Heap;

package body Per_CPU is
   use System.Machine_Code;
   use System.Storage_Elements;

   CPU_Stride : constant Unsigned_64 :=
     ((Unsigned_64 (Per_CPU_Data'Size) + 7) / 8 + 63) and not 63;

   Total_CPUs   : Positive    := 1;
   Pool_Base    : Unsigned_64 := 0;
   Online_Count : Unsigned_32 := 0;

   function Align4K (V : Unsigned_64) return Unsigned_64 is
   begin
      return (V + 16#FFF#) and not 16#FFF#;
   end Align4K;

   function Init_Pool (Count : Positive) return Boolean is
      Raw : System.Address;
   begin
      Total_CPUs := Count;
      Raw := Heap.Alloc (Heap.Low_Heap, Align4K (Unsigned_64 (Count) * CPU_Stride));
      if To_Integer (Raw) = 0 then
         Pool_Base := 0;
         return False;
      end if;

      Pool_Base := Unsigned_64 (To_Integer (Raw));
      for I in 0 .. Count - 1 loop
         declare
            C : Per_CPU_Data
              with Import, Address => Slot_Addr (I);
         begin
            C := (Self_ID => I, others => <>);
         end;
      end loop;
      return True;
   end Init_Pool;

   function Slot_Addr (ID : CPU_ID) return System.Address is
   begin
      return To_Address (Integer_Address (Pool_Base + Unsigned_64 (ID) * CPU_Stride));
   end Slot_Addr;

   procedure Bind_CPU (ID : CPU_ID; Idle : Task_Handle; F_Stack_Base : Unsigned_64) is
      Addr   : constant System.Address := Slot_Addr (ID);
      C      : Per_CPU_Data
        with Import, Address => Addr;
      Unused : Unsigned_32;
      pragma Unreferenced (Unused);
   begin
      C.Self_ID            := ID;
      C.Current            := Idle;
      C.Idle_Task          := Idle;
      C.Feather_Stack_Base := F_Stack_Base;
      C.Feather_Stack_Top  := (F_Stack_Base + Feather_Stack_Size) and not 16#F#;
      C.Online             := 1;

      Asm (Template =>
             "msr tpidr_el1, %0" & ASCII.LF &
             "isb",
           Inputs   => Unsigned_64'Asm_Input ("r", Unsigned_64 (To_Integer (Addr))),
           Clobber  => "memory",
           Volatile => True);

      Unused := SWKT_Atomics.Fetch_Add_U32 (Online_Count'Address, 1);
   end Bind_CPU;

   function Current_CPU_Addr return System.Address is
      Val : Unsigned_64;
   begin
      Asm (Template => "mrs %0, tpidr_el1",
           Outputs  => Unsigned_64'Asm_Output ("=r", Val),
           Volatile => True);
      return To_Address (Integer_Address (Val));
   end Current_CPU_Addr;

   function My_CPU_ID return CPU_ID is
      C : Per_CPU_Data
        with Import, Address => Current_CPU_Addr;
   begin
      return C.Self_ID;
   end My_CPU_ID;

   function Online_CPU_Count return Unsigned_32 is
   begin
      return SWKT_Atomics.Load_Acquire_U32 (Online_Count'Address);
   end Online_CPU_Count;

   procedure Send_IPI (Target : CPU_ID) is
      Affinity : Unsigned_64;
      pragma Unreferenced (Affinity);
   begin
      if Online_CPU_Count <= 1 or else Target >= Total_CPUs then
         return;
      end if;

      Affinity := CPU_Topology.Affinity_Of (Target);
      SWKT_Atomics.DSB_ISHST;
      --  Wire doorbell here when bringing up secondary cores:
      --    QEMU virt (GICv2): GICD_SGIR write for (Target, IPI_SGI_ID)
      --    i.MX8MQ   (GICv3): ICC_SGI1R_EL1 write using Affinity and IPI_SGI_ID
   end Send_IPI;
end Per_CPU;
