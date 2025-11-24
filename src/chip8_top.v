module chip8_top(
  input clk,
  input reset
);

  wire [11:0] mem_addr;
  wire [7:0] mem_read;
  wire [7:0] mem_write;
  wire mem_we;

  cpu u_cpu(
    .clk(clk),
    .reset(reset),
    .mem_read(mem_read),
    .mem_addr(mem_addr),
    .mem_we(mem_we),
    .mem_write(mem_write)
  );

  chip8_memory u_mem (
    .clk(clk),
    .addr(mem_addr),
    .dout(mem_read),
    .we(mem_we),
    .din(mem_write)
  );

endmodule
