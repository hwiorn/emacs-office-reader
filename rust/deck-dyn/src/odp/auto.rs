//! Style registries: automatic styles (content and master page), and the named styles
//! (gradients, picture fills, dashes, arrowheads) that live in `styles.xml`.

use std::collections::{BTreeSet, HashMap};

use odf_writer::Xml;

/// Automatic styles of `content.xml` and of `styles.xml`, one list each, deduplicated by content.
#[derive(Default)]
pub struct Auto {
    pub content: Vec<String>,
    pub master: Vec<String>,
    keys: HashMap<(bool, String), String>,
    pub in_master: bool,
    pub fonts: BTreeSet<String>,
}

impl Auto {
    /// The name of the style of `family` whose children `build` writes, creating it when no
    /// equal style exists in the current part.
    pub fn style(&mut self, family: &str, prefix: &str, parent: Option<&str>, build: impl FnOnce(&mut Xml)) -> Result<String, String> {
        let mut body = Xml::fragment();
        build(&mut body);
        let body = body.finish()?;
        let key = (self.in_master, format!("{family}|{}|{body}", parent.unwrap_or("")));
        if let Some(name) = self.keys.get(&key) {
            return Ok(name.clone());
        }
        let list = if self.in_master { &mut self.master } else { &mut self.content };
        let name = format!("{}{prefix}{}", if self.in_master { "m" } else { "" }, list.len() + 1);
        let mut x = Xml::fragment();
        x.open("style:style").attr("style:name", &name).attr("style:family", family);
        x.attr_opt("style:parent-style-name", parent);
        x.raw(&body);
        x.close();
        list.push(x.finish()?);
        self.keys.insert(key, name.clone());
        Ok(name)
    }

    /// Like [`Auto::style`] for a `text:list-style`, which has its own element.
    pub fn list_style(&mut self, build: impl FnOnce(&mut Xml)) -> Result<String, String> {
        let mut body = Xml::fragment();
        build(&mut body);
        let body = body.finish()?;
        let key = (self.in_master, format!("list|{body}"));
        if let Some(name) = self.keys.get(&key) {
            return Ok(name.clone());
        }
        let list = if self.in_master { &mut self.master } else { &mut self.content };
        let name = format!("{}L{}", if self.in_master { "m" } else { "" }, list.len() + 1);
        let mut x = Xml::fragment();
        x.open("text:list-style").attr("style:name", &name);
        x.raw(&body);
        x.close();
        list.push(x.finish()?);
        self.keys.insert(key, name.clone());
        Ok(name)
    }

    pub fn font(&mut self, name: &str) {
        if !name.is_empty() {
            self.fonts.insert(name.to_string());
        }
    }
}

/// Named styles of `office:styles`, deduplicated by their markup.
#[derive(Default)]
pub struct Named {
    items: Vec<String>,
    names: HashMap<String, String>,
}

impl Named {
    /// The name of the named style of element `element` whose attributes and children `build`
    /// writes; the name is chosen here and written as `draw:name`.
    pub fn get(&mut self, element: &str, prefix: &str, build: impl FnOnce(&mut Xml)) -> Result<String, String> {
        let mut body = Xml::fragment();
        body.open(element);
        build(&mut body);
        body.close();
        let body = body.finish()?;
        if let Some(name) = self.names.get(&body) {
            return Ok(name.clone());
        }
        let name = format!("{prefix}{}", self.items.iter().filter(|i| i.starts_with(&format!("<{element} "))).count() + 1);
        let named = body.replacen(&format!("<{element}"), &format!("<{element} draw:name=\"{name}\""), 1);
        self.items.push(named);
        self.names.insert(body, name.clone());
        Ok(name)
    }

    pub fn write(&self, x: &mut Xml) {
        for i in &self.items {
            x.raw(i);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn equal_styles_share_a_name_per_part() {
        let mut a = Auto::default();
        let one = a.style("graphic", "gr", None, |x| {
            x.open("style:graphic-properties").attr("draw:fill", "none");
            x.close();
        });
        let again = a.style("graphic", "gr", None, |x| {
            x.open("style:graphic-properties").attr("draw:fill", "none");
            x.close();
        });
        assert_eq!(one.clone().unwrap(), "gr1");
        assert_eq!(one, again);
        a.in_master = true;
        let master = a.style("graphic", "gr", None, |x| {
            x.open("style:graphic-properties").attr("draw:fill", "none");
            x.close();
        });
        assert_eq!(master.unwrap(), "mgr1");
        assert_eq!((a.content.len(), a.master.len()), (1, 1));
    }

    #[test]
    fn named_styles_get_draw_names() {
        let mut n = Named::default();
        let g = n.get("draw:gradient", "Gradient", |x| {
            x.attr("draw:style", "linear");
        });
        assert_eq!(g.unwrap(), "Gradient1");
        let mut x = Xml::fragment();
        x.open("r");
        n.write(&mut x);
        x.close();
        assert!(x.finish().unwrap().contains("<draw:gradient draw:name=\"Gradient1\" draw:style=\"linear\"/>"));
    }
}
