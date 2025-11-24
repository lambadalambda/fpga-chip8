module cpu (
  input clk,
  input reset,
  output reg [7:0] v0
);

  always @(posedge clk) begin
    if (reset) begin
      v0 <= 8'h00;
      $display("testiiii");
    end else begin
      v0 <= v0 + 1;
    end
  end

endmodule
