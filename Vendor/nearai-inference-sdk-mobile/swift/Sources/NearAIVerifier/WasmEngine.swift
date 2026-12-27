/// Runs the pinned modules.
protocol WasmEngine: Sendable {
    func load(_ module: VerifierModule) throws -> any LoadedModule
}

protocol LoadedModule: AnyObject, Sendable {
    func callAllocRun(input: [UInt8], limits: VerifierLimits) throws -> [UInt8]
    func runCommand(stdin: [UInt8], limits: VerifierLimits) throws -> [UInt8]
    func close()
}
