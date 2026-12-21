const _ = require('lodash');

exports.greet = (name) => _.template('Hello, <%= name %>!')({ name });
