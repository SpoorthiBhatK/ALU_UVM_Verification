class dino_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(dino_scoreboard)
 
  uvm_tlm_analysis_fifo #(dino_seq_item) ip_mon_fifo;
  uvm_tlm_analysis_fifo #(dino_seq_item) op_mon_fifo;
 
  dino_seq_item ip_mon;
  dino_seq_item op_mon;
 
  int row_cnt = 0;
  int col_cnt = 0;
  int frame_count = 0;
  int error_count = 0;
  int start_count = 0;
  int skip_op_count = 0;
  bit frame_valid = 0;
  bit [3839:0] start_bitmap [0:479];
  bit [3839:0] collision_bitmap [0:479];
  bit [3839:0] win_bitmap [0:479];
  bit [15:0] pos;
  bit [6399:0] expected [0:524];
 
  int bitmap_type = 0;
  function new(string name = "dino_scoreboard",
               uvm_component parent);
    super.new(name,parent);
    ip_mon_fifo = new("ip_mon_fifo",this);
    op_mon_fifo = new("op_mon_fifo",this);
  endfunction
 
  task automatic lfsr(input dino_seq_item trans,ref bit [15:0] pos);
    bit feedback;
    if (!trans.rst_n || trans.ui_in[0])
      pos = 16'h919B;
    else begin
		feedback = pos[15] ^ pos[11] ^ pos[6] ^ pos[4] ^ pos[0] ^ pos[1];
        pos = {pos[14:0], feedback};
    end
  endtask
 
  function automatic bit [5:0] calculate_rgb(int x, int y);
    if(x >= 640 || y >= 480)
      return 6'b000000;
    if(bitmap_type == 0)
      return start_bitmap[y][(639-x)*6 +: 6];
    else if(bitmap_type == 1)
      return collision_bitmap[y][(639-x)*6 +: 6];
    else
      return win_bitmap[y][(639-x)*6 +: 6];
  endfunction
 
  task generate_exp();
    bit hsync, vsync;
    bit [5:0] rgb;
    int prev_x, prev_y;
    for(int j = 0; j < 525; j++) begin
      for(int i = 0; i < 800; i++) begin
        if(i == 0) begin
          prev_x = 799;
          if(j == 0)
            prev_y = 524;
          else
            prev_y = j-1;
        end
        else begin
          prev_x = i-1;
          prev_y = j;
        end
        hsync = !((prev_x >= 656) && (prev_x <= 751));
        vsync = !((prev_y >= 490) && (prev_y <= 491));
        rgb = calculate_rgb(i,j);
        expected[j][i*8 +: 8] =
          {hsync,rgb[0],rgb[2],rgb[4],
           vsync,rgb[1],rgb[3],rgb[5]};
      end
    end
  endtask
 
  task run_phase(uvm_phase phase);
    bit [7:0] exp_pixel;
    $readmemb("dino_start_000_ball_ground_full_ball.txt",start_bitmap);
    $readmemb("dino_collision_obstacle.txt",collision_bitmap);
	$readmemb("dino_win.txt",win_bitmap);
    forever begin
      // Get input transaction
      ip_mon_fifo.get(ip_mon);
      lfsr(ip_mon,pos);
      // Hardware reset
      if(!ip_mon.rst_n) begin
        // Consume corresponding output transaction
        op_mon_fifo.get(op_mon);
        row_cnt = 0;
        col_cnt = 0;
        frame_count = 0;
        error_count = 0;
        start_count = 0;
        skip_op_count = 0;
        frame_valid = 0;
        bitmap_type = 0;
      end
      else begin
        // Detect soft reset and discard next two output transactions
        if(ip_mon.ui_in[1]) begin
          skip_op_count = 2;
          bitmap_type = 0;
          generate_exp();
        end
        // Get exactly one output transaction per input transaction
        op_mon_fifo.get(op_mon);
        // Skip output comparison for two transactions
        if(skip_op_count > 0) begin
          skip_op_count--;
        end
 
        else begin
          // Initial reset delay
          if(start_count < 3)
            start_count++;
          if(start_count == 3 && !frame_valid) begin
            bitmap_type = 0;
            generate_exp();
            frame_valid = 1;
          end
          // Collision and win expected frame generation
          if(col_cnt == 0 && row_cnt == 0) begin
            if(ip_mon.collision && frame_count == 139) begin
              bitmap_type = 1;
              generate_exp();
            end
            else if(ip_mon.win && frame_count == 157) begin
              bitmap_type = 2;
              generate_exp();
            end
          end
 
          // START comparison
          if(frame_valid &&
             ip_mon.ui_in[1] &&
             skip_op_count == 0) begin
            exp_pixel = expected[row_cnt][col_cnt*8 +: 8];
            if(op_mon.uo_out !== exp_pixel) begin
              error_count++;
              `uvm_error("DINO_SCB",$sformatf("START Mismatch X=%0d Y=%0d Expected=%h Actual=%h",col_cnt,row_cnt,exp_pixel,op_mon.uo_out))
            end
          end
          // COLLISION comparison
          else if(frame_valid &&
                  ip_mon.collision &&
                  frame_count == 139) begin
            exp_pixel = expected[row_cnt][col_cnt*8 +: 8];
            if(op_mon.uo_out !== exp_pixel) begin
              error_count++;
              `uvm_error("DINO_SCB",$sformatf("COLLISION Mismatch X=%0d Y=%0d Expected=%h Actual=%h",col_cnt,row_cnt,exp_pixel,op_mon.uo_out))
            end
          end
 
          // WIN comparison
          else if(frame_valid &&
                  ip_mon.win &&
                  frame_count == 157) begin
            if((row_cnt >= 20 && row_cnt <= 55) &&
               ((col_cnt >= 510 && col_cnt <= 559) ||
                (col_cnt >= 586 && col_cnt <= 589))) begin
              exp_pixel = expected[row_cnt][col_cnt*8 +: 8];
              if(op_mon.uo_out !== exp_pixel) begin
                error_count++;
				  `uvm_error("DINO_SCB", $sformatf("WIN Mismatch X=%0d Y=%0d Expected=%h Actual=%h",col_cnt,row_cnt,exp_pixel,op_mon.uo_out))
              end
            end
          end
        end
        // Pixel counter update
        if(col_cnt == 799) begin
          col_cnt = 0;
          if(row_cnt == 524) begin
            row_cnt = 0;
            frame_count++;
            if(frame_valid) begin
              if(error_count == 0)
                `uvm_info("DINO_SCB",$sformatf("FRAME %0d PASSED",frame_count),UVM_LOW)
              else
                `uvm_error("DINO_SCB",
						   $sformatf("FRAME %0d FAILED. Errors=%0d", frame_count,error_count))
              error_count = 0;
            end
          end
          else
            row_cnt++;
        end
        else
          col_cnt++;
      end
    end
  endtask
endclass
