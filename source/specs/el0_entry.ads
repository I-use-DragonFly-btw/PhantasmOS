with Interfaces;
with SWKT_Types;

package EL0_Entry is
   use Interfaces;

   function Spawn_EL0_Stub (Arg : Unsigned_64 := 0) return SWKT_Types.Task_Handle;

   --  Loads a VFS executable (requiring Node_File and owner Perm_X) into an
   --  isolated user address space and spawns it as an EL0 task starting in R/.
   function Spawn_EL0_Path
     (Path      : String;
      Entry_Off : Unsigned_64 := 0;
      Arg       : Unsigned_64 := 0) return SWKT_Types.Task_Handle;
end EL0_Entry;
