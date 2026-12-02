use crate::{FileContentProvider, FileProgress, files::report_error};
use std::{
    fs::File,
    io::{self, Read, Seek, SeekFrom, Write},
    sync::Arc,
};

// Shared by cloned native streams; only requested bytes are fetched. Disk-backed
// replay supports seeking without requiring seek support from a remote provider.
pub(crate) struct Spool {
    provider: Arc<dyn FileContentProvider>,
    index: usize,
    size: u64,
    reader: Option<Box<dyn Read + Send>>,
    cache: Option<File>,
    fetched: u64,
    checked_end: bool,
    failure: Option<String>,
}

impl Spool {
    pub fn new(provider: Arc<dyn FileContentProvider>, index: usize, size: u64) -> Self {
        Self {
            provider,
            index,
            size,
            reader: None,
            cache: None,
            fetched: 0,
            checked_end: false,
            failure: None,
        }
    }
    pub fn read_at(&mut self, offset: u64, output: &mut [u8]) -> io::Result<usize> {
        if output.is_empty() || offset >= self.size {
            return Ok(0);
        }
        if let Some(message) = &self.failure {
            return Err(io::Error::other(message.clone()));
        }
        let result = self.read_inner(offset, output);
        if let Err(error) = &result {
            report_error(self.provider.as_ref(), self.index, error);
            self.failure = Some(error.to_string());
        }
        result
    }
    fn read_inner(&mut self, offset: u64, output: &mut [u8]) -> io::Result<usize> {
        let end = offset.saturating_add(output.len() as u64).min(self.size);
        if self.cache.is_none() {
            self.cache = Some(tempfile::tempfile()?);
        }
        if self.reader.is_none() {
            self.reader = Some(self.provider.open(self.index)?);
        }
        let reader = self
            .reader
            .as_mut()
            .ok_or_else(|| io::Error::other("missing file reader"))?;
        let cache = self
            .cache
            .as_mut()
            .ok_or_else(|| io::Error::other("missing file cache"))?;
        let mut buffer = [0; 64 * 1024];
        while self.fetched < end {
            let wanted = (end - self.fetched).min(buffer.len() as u64) as usize;
            let count = match reader.read(&mut buffer[..wanted]) {
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                result => result?,
            };
            if count == 0 {
                return Err(io::Error::new(
                    io::ErrorKind::UnexpectedEof,
                    "provider returned a truncated file",
                ));
            }
            cache.seek(SeekFrom::Start(self.fetched))?;
            cache.write_all(&buffer[..count])?;
            self.fetched += count as u64;
            self.provider.progress(FileProgress::Advanced {
                index: self.index,
                bytes: self.fetched,
                total: self.size,
            });
        }
        if self.fetched == self.size && !self.checked_end {
            loop {
                match reader.read(&mut buffer[..1]) {
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                    Ok(0) => {
                        self.checked_end = true;
                        break;
                    }
                    Ok(_) => {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            "provider exceeded declared file size",
                        ));
                    }
                    Err(error) => return Err(error),
                }
            }
        }
        let count = self.size.saturating_sub(offset).min(output.len() as u64) as usize;
        cache.seek(SeekFrom::Start(offset))?;
        cache.read_exact(&mut output[..count])?;
        Ok(count)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    struct Provider {
        opens: AtomicUsize,
        bytes: Vec<u8>,
    }
    impl FileContentProvider for Provider {
        fn open(&self, _: usize) -> io::Result<Box<dyn Read + Send>> {
            self.opens.fetch_add(1, Ordering::SeqCst);
            Ok(Box::new(io::Cursor::new(self.bytes.clone())))
        }
    }
    #[test]
    fn opens_lazily_and_replays_seeks_without_reopening() {
        let provider = Arc::new(Provider {
            opens: AtomicUsize::new(0),
            bytes: b"abcdef".to_vec(),
        });
        let mut spool = Spool::new(provider.clone(), 0, 6);
        assert_eq!(provider.opens.load(Ordering::SeqCst), 0);
        assert_eq!(spool.read_at(0, &mut []).unwrap(), 0);
        assert_eq!(provider.opens.load(Ordering::SeqCst), 0);
        let mut bytes = [0; 2];
        assert_eq!(spool.read_at(3, &mut bytes).unwrap(), 2);
        assert_eq!(&bytes, b"de");
        assert_eq!(spool.fetched, 5);
        spool.read_at(0, &mut bytes).unwrap();
        assert_eq!(&bytes, b"ab");
        assert_eq!(spool.fetched, 5);
        assert_eq!(spool.read_at(5, &mut bytes).unwrap(), 1);
        assert_eq!(provider.opens.load(Ordering::SeqCst), 1);
    }
    #[test]
    fn rejects_short_and_excess_data() {
        for (bytes, size) in [(b"a".to_vec(), 2), (b"abc".to_vec(), 2)] {
            let provider = Arc::new(Provider {
                opens: AtomicUsize::new(0),
                bytes,
            });
            let mut spool = Spool::new(provider, 0, size);
            assert!(spool.read_at(0, &mut [0; 2]).is_err());
            assert!(spool.read_at(0, &mut [0; 2]).is_err());
        }
    }
}
