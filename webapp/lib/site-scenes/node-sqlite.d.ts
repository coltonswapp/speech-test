// The parts of node:sqlite (Node 22.5+) the jmdict scripts use. @types/node
// in this project predates the module.
declare module "node:sqlite" {
  export class StatementSync {
    all(...params: unknown[]): unknown[];
  }
  export class DatabaseSync {
    constructor(path: string, options?: { readOnly?: boolean });
    prepare(sql: string): StatementSync;
    close(): void;
  }
}
