with Interfaces;

package Kernel_Version is
   use Interfaces;

   Major   : constant Unsigned_32 := 0;
   Release : constant Unsigned_32 := 2;

   Zero : constant Natural := Character'Pos ('0');

   --  Pure compile-time string assembly (0..99); zero runtime overhead
   Tag : constant String :=
     "V"
     & (if Major >= 10
        then (1 => Character'Val (Zero + Natural (Major / 10)))
        else "")
     & Character'Val (Zero + Natural (Major mod 10))
     & "R"
     & (if Release >= 10
        then (1 => Character'Val (Zero + Natural (Release / 10)))
        else "")
     & Character'Val (Zero + Natural (Release mod 10));

   Banner : constant String := "PhantasmOS " & Tag;
end Kernel_Version;
