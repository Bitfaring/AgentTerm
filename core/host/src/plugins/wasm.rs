//! Runs a plugin's WebAssembly. It has no memory but its own, and nothing to call but `call`.

use agentterm_plugin::SECTION;
use serde_json::Value;
use wasmi::{
    Caller, Config, Engine, Error, Linker, Memory, Module, Store, StoreLimits, StoreLimitsBuilder, TypedFunc,
};

const MOST_MEMORY: usize = 256 * 1024 * 1024;
/// About as many steps as take ten seconds. A plugin that needs more for one thing hangs.
const STEPS: u64 = 5_000_000_000;

/// Takes what a plugin asks for, and answers it.
pub type Carry = Box<dyn Fn(Vec<u8>) -> Vec<u8>>;

struct Around {
    carry: Carry,
    limits: StoreLimits,
}

pub struct Instance {
    store: Store<Around>,
    memory: Memory,
    room: TypedFunc<u32, u32>,
    take: TypedFunc<(u32, u32), u64>,
}

fn engine() -> Engine {
    let mut config = Config::default();
    config.consume_fuel(true).allow_start_fn(false);
    Engine::new(&config)
}

/// Reads what a file says it is, without running any of it.
pub fn manifest(file: &[u8]) -> Result<Vec<u8>, String> {
    let module = Module::new(&engine(), file).map_err(|_| "This file is not a plugin.")?;
    let mut sections = module.custom_sections();
    sections
        .find(|section| section.name() == SECTION)
        .map(|section| section.data().to_vec())
        .ok_or_else(|| "This file is not an AgentTerm plugin.".into())
}

impl Instance {
    pub fn new(file: &[u8], carry: Carry) -> Result<Self, String> {
        let engine = engine();
        let broken = |error: Error| format!("It could not be started: {error}");
        let module = Module::new(&engine, file).map_err(broken)?;
        let limits = StoreLimitsBuilder::new()
            .memory_size(MOST_MEMORY)
            .memories(1)
            .instances(1)
            .build();
        let mut store = Store::new(&engine, Around { carry, limits });
        store.limiter(|around| &mut around.limits);
        store.set_fuel(STEPS).map_err(broken)?;
        let mut linker = Linker::new(&engine);
        linker
            .func_wrap("agentterm", "call", call)
            .map_err(|error| error.to_string())?;
        let instance = linker
            .instantiate_and_start(&mut store, &module)
            .map_err(broken)?;
        let memory = instance
            .get_memory(&store, "memory")
            .ok_or("It has no memory of its own.")?;
        let room = instance
            .get_typed_func(&store, "agentterm_room")
            .map_err(broken)?;
        let take = instance
            .get_typed_func(&store, "agentterm_take")
            .map_err(broken)?;
        Ok(Self {
            store,
            memory,
            room,
            take,
        })
    }

    pub fn take(&mut self, message: &[u8]) -> Result<Value, String> {
        self.try_take(message).map_err(|error| {
            if self.store.get_fuel().is_ok_and(|left| left == 0) {
                "It took too long.".into()
            } else {
                error.to_string()
            }
        })
    }

    fn try_take(&mut self, message: &[u8]) -> Result<Value, Error> {
        self.store.set_fuel(STEPS)?;
        let place = self.room.call(&mut self.store, message.len() as u32)?;
        self.memory.write(&mut self.store, place as usize, message)?;
        let answer = self.take.call(&mut self.store, (place, message.len() as u32))?;
        let answer = read(self.memory.data(&self.store), answer)?;
        Ok(serde_json::from_slice(answer).unwrap_or_default())
    }
}

/// A place in its upper half and a length in its lower, both the plugin's word only.
fn read(memory: &[u8], text: u64) -> Result<&[u8], Error> {
    let (place, length) = ((text >> 32) as usize, text as u32 as usize);
    memory
        .get(place..place + length)
        .ok_or_else(|| Error::new("it said a text is outside its memory"))
}

fn call(mut caller: Caller<'_, Around>, place: u32, length: u32) -> Result<u64, Error> {
    let gone = || Error::new("it has no memory of its own");
    let memory = caller
        .get_export("memory")
        .and_then(|found| found.into_memory())
        .ok_or_else(gone)?;
    let text = read(memory.data(&caller), u64::from(place) << 32 | u64::from(length))?.to_vec();
    let answer = (caller.data().carry)(text);
    let room = caller
        .get_export("agentterm_room")
        .and_then(|found| found.into_func())
        .ok_or_else(gone)?
        .typed::<u32, u32>(&caller)?;
    let place = room.call(&mut caller, answer.len() as u32)?;
    memory.write(&mut caller, place as usize, &answer)?;
    Ok(u64::from(place) << 32 | answer.len() as u64)
}
