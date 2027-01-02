package Shell_Boot is
   --  Copies __user_shell_start..__user_shell_end into R/programs/base/shell
   --  with VFS.Default_Exec_Mode. Returns True on success.
   function Install return Boolean;
end Shell_Boot;
