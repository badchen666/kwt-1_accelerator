#include "Vtb_competition_C_sysbus32.h"
#include "verilated.h"
#include "verilated_saif_c.h"
#include <cstdio>
#include <memory>
#include <stdexcept>
#include <cstdlib>
static bool opening=false,closing=false,ended=false;
static int first_cycle=0,last_cycle=0,completed=0,boundaries=0;
extern "C" void cold_begin(int cycle){opening=true;first_cycle=cycle;}
extern "C" void epower_task(int sequence,int cycle){if(sequence!=0)throw std::runtime_error("Only one cold task allowed");++boundaries;closing=true;last_cycle=cycle;}
extern "C" void epower_completed(int layers){completed=layers;}
extern "C" void epower_end(){ended=true;}
int main(int argc,char** argv){
 auto context=std::make_unique<VerilatedContext>();context->threads(1);context->commandArgs(argc,argv);context->traceEverOn(true);
 auto model=std::make_unique<Vtb_competition_C_sysbus32>(context.get());
 std::unique_ptr<VerilatedSaifC> trace,origin;uint64_t beginning=0,finish=0;bool captured=false;bool no_activity=context->commandArgsPlusMatch("no_activity")[0]!=0;
 while(!context->gotFinish()){
  model->eval();
  if(opening){
   if(context->timeprecision()!=-15)throw std::runtime_error("Expected fs precision");
   beginning=context->time();if(!no_activity){trace=std::make_unique<VerilatedSaifC>();origin=std::make_unique<VerilatedSaifC>();
   trace->dumpvars(99,"TOP.tb_competition_C_sysbus32.dut");origin->dumpvars(99,"TOP.tb_competition_C_sysbus32.dut");
   model->trace(trace.get(),99);model->trace(origin.get(),99);
   origin->open("origin.saif");origin->dump(0);origin->close();trace->open("activity.saif");}opening=false;
  }
  if(trace&&!captured)trace->dump(context->time()-beginning);
  if(closing){
   if((!trace&&!no_activity)||captured)throw std::runtime_error("Invalid cold window");
   finish=context->time();if(trace)trace->close();captured=true;closing=false;auto ticks=finish-beginning;
   if(ticks%6666667ULL)throw std::runtime_error("Cold window edges not clock aligned");
   auto clocks=ticks/6666667ULL;
   if(std::llabs((long long)clocks-(last_cycle-first_cycle))>1)throw std::runtime_error("Cycle/time disagreement");
   std::printf("COLD_WINDOW passed=1 tasks=1 layers=12 first_cycle=%d last_cycle=%d cycles=%llu begin_ticks=%llu end_ticks=%llu duration_ticks=%llu period_fs=6666667\n",first_cycle,last_cycle,(unsigned long long)clocks,(unsigned long long)beginning,(unsigned long long)finish,(unsigned long long)ticks);std::fflush(stdout);
  }
  if(!model->eventsPending())break;context->time(model->nextTimeSlot());
 }
 model->final();if(!captured||!ended||completed!=12||boundaries!=1)throw std::runtime_error("Incomplete cold task");return 0;
}
