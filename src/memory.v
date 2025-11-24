module chip8_memory (
  input clk,
  input [11:0] addr,
  output reg [7:0] dout,
  input we,
  input [7:0] din 
);

  reg [7:0] ram [0:4095];

  always @(posedge clk) begin
    dout <= ram[addr];
    if(we)
      ram[addr] <= din;
  end

endmodule

