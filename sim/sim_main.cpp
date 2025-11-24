#include "Vcpu.h"
#include "verilated.h"

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);

  Vcpu* top = new Vcpu;

  top->reset = 1;
  top->clk = 0;
  top->eval();

  top->reset = 0;

  for(int i = 0; i < 10; i++) {
    top->clk = 0;
    top->eval();

    top->clk = 1;
    top->eval();
    
    printf("After tick %d, v0 = %d\n", i, top->v0);
  }

  delete top;
  return 0;
}
