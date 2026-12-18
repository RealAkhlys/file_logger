# Contributing to InstallTrace

Thank you for your interest in contributing to InstallTrace!

## Guidelines

1. **Zero External Dependencies**: Core functionality must work on a stock Windows 10/11 machine using built-in Windows PowerShell 5.1+ and .NET Framework assemblies.
2. **Portability First**: Never hardcode drive letters, usernames, or machine-specific paths. Always use `[Environment]::GetFolderPath(...)` or `[Environment]::ExpandEnvironmentVariables(...)`.
3. **Safety Guards**: Any feature that modifies or deletes files or registry entries must respect `Safety.ps1` guards (`Test-IsProtectedPath`, `Test-IsProtectedRegistryKey`), default to Recycle Bin deletion, and support `-DryRun`.
4. **Tests**: Add or update tests in `tests/Run-Tests.ps1` and ensure all tests pass before submitting a pull request:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
   ```
