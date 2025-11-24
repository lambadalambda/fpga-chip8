module cpu_tb;

  reg clk = 0;
  reg reset = 1;
  wire [7:0] v0;

  cpu uut(
    .clk(clk),
    .reset(reset),
    .v0(v0)
  );

  always #10 clk = ~clk;

  initial begin
    $display("starting testbench");

    #50 reset = 0;

    #200 $finish;
  end

endmodule
