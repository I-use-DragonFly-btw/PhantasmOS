package Kernel is
   procedure Kmain
     with Export,
          Convention    => C,
          External_Name => "kmain",
          No_Return;
end Kernel;
