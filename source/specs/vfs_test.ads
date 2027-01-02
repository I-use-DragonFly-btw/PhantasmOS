package VFS_Test is
   --  Runs kernel-mode VFS smoke tests against the initialized ramfs:
   --  R/ & D/ roots, V* naming rules, leading-'/' rejection, strict
   --  trailing-'/' directory semantics, case sensitivity, read/write/EOF,
   --  20-bit R/W/X/L/D attributes, and unlink protections.
   procedure Run;
end VFS_Test;
